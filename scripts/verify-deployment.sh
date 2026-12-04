#!/usr/bin/env bash
# CoolStore Monolith — comprehensive health verification (mig-deploy step 9)
#
# Checks (exit non-zero on any FAIL):
#   9.1 Pod status        — app + dependency pods Running and Ready
#   9.2 Service           — coolstore-monolith Service with live endpoints
#   9.3 Route             — edge-TLS Route reachable, health endpoints 200
#   9.4 API endpoints     — graph-derived REST paths (rgctl index of this repo):
#                             /services/products, /services/orders, /services/cart/{id}
#                           secured by OIDC: 401 without a token is a PASS
#                           (200 expected when TOKEN env var is set)
#   9.5 Dependency connectivity — TCP from an app pod to PostgreSQL/Keycloak/AMQ
#   9.6 Flyway + seed data (migration task 6.4) — flyway_schema_history and
#                           seeded rows on the in-cluster PostgreSQL
#
# Usage: scripts/verify-deployment.sh [-n NAMESPACE] [--base-url URL] [--token TOKEN]
# Env:   NAMESPACE, TOKEN (optional OIDC bearer token for authenticated checks)
set -uo pipefail

APP_NAME="coolstore-monolith"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NAMESPACE="${NAMESPACE:-coolstore}"
BASE_URL=""

PASS=0; FAIL=0; WARN=0
pass() { PASS=$((PASS+1)); printf '  \033[1;32m✓\033[0m %s\n' "$*"; }
fail() { FAIL=$((FAIL+1)); printf '  \033[1;31m✗\033[0m %s\n' "$*"; }
warn() { WARN=$((WARN+1)); printf '  \033[1;33m⚠\033[0m %s\n' "$*"; }
section() { printf '\n\033[1;34m[verify]\033[0m %s\n' "$*"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace) NAMESPACE="$2"; shift 2 ;;
    --base-url)     BASE_URL="$2"; shift 2 ;;
    --token)        TOKEN="$2"; shift 2 ;;
    -h|--help)      grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)              echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
TOKEN="${TOKEN:-${TOKEN_ENV:-}}"

command -v oc >/dev/null 2>&1 || { echo "oc CLI not found" >&2; exit 2; }
oc whoami >/dev/null 2>&1 || { echo "not logged into OpenShift" >&2; exit 2; }

########################################################################
# 9.1 Pod status
########################################################################
section "9.1 Pod status"
check_pods() {
  local label="$1" what="$2" pods phase ready
  pods=$(oc get pods -n "$NAMESPACE" -l "app=$label" -o name 2>/dev/null)
  if [[ -z "$pods" ]]; then warn "no pods found for $what (app=$label)"; return; fi
  while read -r pod; do
    pod="${pod#pod/}"
    phase=$(oc get pod "$pod" -n "$NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)
    ready=$(oc get pod "$pod" -n "$NAMESPACE" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
    if [[ "$phase" == "Running" && "$ready" == "True" ]]; then
      pass "$what pod $pod: Running/Ready"
    else
      fail "$what pod $pod: phase=$phase ready=$ready"
      oc logs "$pod" -n "$NAMESPACE" --tail=20 2>/dev/null | sed 's/^/      /'
    fi
  done <<< "$pods"
}
check_pods "$APP_NAME" "app"
for dep in postgresql keycloak amq-broker; do
  if oc get deployment,statefulset "$dep" -n "$NAMESPACE" >/dev/null 2>&1; then
    check_pods "$dep" "$dep"
  else
    warn "$dep not deployed in this namespace (external/managed?) — skipping pod check"
  fi
done

########################################################################
# 9.2 Service
########################################################################
section "9.2 Service"
if oc get service "$APP_NAME" -n "$NAMESPACE" >/dev/null 2>&1; then
  SVC_PORT=$(oc get service "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.ports[0].port}')
  ENDPOINTS=$(oc get endpoints "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.subsets[0].addresses[0].ip}' 2>/dev/null)
  pass "Service $APP_NAME:$SVC_PORT"
  if [[ -n "$ENDPOINTS" && "$ENDPOINTS" != "none" ]]; then
    pass "endpoints backing the service: $ENDPOINTS"
  else
    fail "no endpoints behind Service $APP_NAME"
  fi
else
  fail "Service $APP_NAME not found"
fi

########################################################################
# 9.3 Route + health endpoints
########################################################################
section "9.3 Route"
if [[ -z "$BASE_URL" ]]; then
  ROUTE_HOST=$(oc get route "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.host}' 2>/dev/null)
  [[ -n "$ROUTE_HOST" ]] || { fail "Route $APP_NAME not found"; ROUTE_HOST=""; }
  BASE_URL="https://${ROUTE_HOST}"
fi
if [[ -n "${ROUTE_HOST:-}" ]]; then
  pass "Route: $BASE_URL (TLS: $(oc get route "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.tls.termination}' 2>/dev/null || echo none))"
fi
http_code() { curl -sk -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null || echo 000; }

########################################################################
# 9.4 Endpoint tests (graph-derived from the rgctl index of this repo:
#     JAX-RS endpoints under @ApplicationPath("/services"), public health
#     paths from quarkus.http.auth.permission in application.properties)
########################################################################
section "9.4 API endpoints (graph-derived)"
for path in "/" "/q/health/live" "/q/health/ready"; do
  code=$(http_code "$BASE_URL$path")
  [[ "$code" == "200" ]] && pass "GET $path -> $code" || fail "GET $path -> $code (expected 200)"
done
for path in "/services/products" "/services/orders" "/services/cart/verify-probe"; do
  code=$(http_code "$BASE_URL$path")
  if [[ -n "$TOKEN" ]]; then
    acode=$(curl -sk -o /dev/null -w '%{http_code}' --max-time 10 -H "Authorization: Bearer $TOKEN" "$BASE_URL$path" 2>/dev/null || echo 000)
    [[ "$acode" == "200" ]] && pass "GET $path -> $acode (authenticated)" || fail "GET $path -> $acode (expected 200 with token)"
  else
    case "$code" in
      200|401|403) pass "GET $path -> $code (reachable, OIDC enforced)" ;;
      *) fail "GET $path -> $code (expected 200/401/403)" ;;
    esac
  fi
done

########################################################################
# 9.5 Dependency connectivity (TCP from an app pod)
########################################################################
section "9.5 Dependency connectivity"
APP_POD=$(oc get pods -n "$NAMESPACE" -l "app=$APP_NAME" -o name 2>/dev/null | head -1 | sed 's|^pod/||')
if [[ -n "$APP_POD" ]]; then
  for dep in postgresql:5432 keycloak:8081 amq-broker:5672; do
    host="${dep%%:*}"; port="${dep#*:}"
    if ! oc get service "$host" -n "$NAMESPACE" >/dev/null 2>&1; then
      warn "service $host not in namespace — skipping (external?)"
      continue
    fi
    result=$(oc exec "$APP_POD" -n "$NAMESPACE" -- bash -c "timeout 5 bash -c '</dev/tcp/$host/$port' 2>/dev/null && echo connected" 2>/dev/null || echo failed)
    if [[ "$result" == *"connected"* ]]; then
      pass "app pod can connect to $host:$port"
    else
      fail "app pod cannot connect to $host:$port"
    fi
  done
else
  warn "no app pod available for connectivity checks"
fi

########################################################################
# 9.6 Flyway schema history + seed data (migration task 6.4)
########################################################################
section "9.6 Flyway schema history + seed data"
PG_POD="postgresql-0"
if oc get pod "$PG_POD" -n "$NAMESPACE" >/dev/null 2>&1; then
  psql() { oc exec "$PG_POD" -n "$NAMESPACE" -- psql -U coolstore -d coolstore -tA -c "$1" 2>/dev/null; }
  HISTORY=$(psql "SELECT version || '|' || description || '|' || success FROM flyway_schema_history ORDER BY installed_rank")
  if [[ -z "$HISTORY" ]]; then
    fail "flyway_schema_history empty or unreadable"
  else
    while read -r row; do
      [[ -z "$row" ]] && continue
      if [[ "$row" == *"|true" || "$row" == *"|t" ]]; then
        pass "Flyway $(echo "$row" | tr '|)' '  (' )"
      else
        fail "Flyway $row (not successful)"
      fi
    done <<< "$HISTORY"
    for t in PRODUCT INVENTORY; do
      count=$(psql "SELECT COUNT(*) FROM $t")
      if [[ -n "$count" && "$count" -gt 0 ]]; then
        pass "seeded data: $t has $count rows"
      else
        fail "seeded data: $t empty"
      fi
    done
  fi
else
  warn "PostgreSQL pod not found in namespace — skipping Flyway checks (external DB?)"
fi

########################################################################
# Summary
########################################################################
printf '\n=========================================\n'
printf '  VERIFICATION: %d passed, %d failed, %d warnings\n' "$PASS" "$FAIL" "$WARN"
printf '=========================================\n'
[[ "$FAIL" -eq 0 ]] || exit 1
exit 0
