#!/usr/bin/env bash
# =============================================================================
# CoolStore deployment health verification (mig-deploy step 9)
#
# Comprehensive checks against a running OpenShift deployment:
#   9.1  Pod status + readiness (app + dependencies)
#   9.2  Service accessibility (in-cluster, from the app pod - it ships curl)
#   9.3  Route accessibility (/q/health through the external route)
#   9.4  Endpoint tests - REST paths derived from the rgctl graph
#        (Endpoint classes -> class-level @Path), with a static fallback.
#        Public paths expect 200; /services/* expect 200/401/403 (OIDC-guarded,
#        401 without a token proves the endpoint exists AND is protected).
#   9.5  Dependency connectivity from the app pod (PostgreSQL/AMQ TCP,
#        Keycloak HTTP)
#
# Usage: ./scripts/verify-deployment.sh [-n namespace] [--route URL] [--skip-pod-tests]
# Exit code 0 = all checks passed; 1 = failures (see summary).
# =============================================================================
set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

NAMESPACE="coolstore-dev"
APP_NAME="coolstore"
ROUTE_URL_OVERRIDE=""
SKIP_POD_TESTS="false"
DEPS="postgres amq-broker keycloak"

log()  { printf '[verify] %s\n' "$*"; }
ok()   { printf '[verify] ✓ %s\n' "$*"; }
warn() { printf '[verify] ⚠ %s\n' "$*" >&2; }
fail() { printf '[verify] ✗ %s\n' "$*" >&2; FAILURES=$((FAILURES+1)); }

while [ $# -gt 0 ]; do
  case "$1" in
    -n|--namespace) NAMESPACE="${2:?}"; shift 2;;
    --route) ROUTE_URL_OVERRIDE="${2:?}"; shift 2;;
    --skip-pod-tests) SKIP_POD_TESTS="true"; shift;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    *) echo "unknown option: $1" >&2; exit 2;;
  esac
done

command -v oc >/dev/null 2>&1 || { echo "[verify] ERROR: oc CLI not found" >&2; exit 2; }
oc whoami &>/dev/null || { echo "[verify] ERROR: not logged into OpenShift" >&2; exit 2; }

FAILURES=0
http_code() { # http_code <url> [extra curl args...]
  curl -s -o /dev/null -w '%{http_code}' --connect-timeout 10 --max-time 30 -k "$@" 2>/dev/null || echo 000
}

# --- 9.1 Pod health ----------------------------------------------------------
echo "=== 9.1 Pod Health Check ==="
check_workload() { # check_workload <label-selector> <name>
  local pods name="$2" pod phase ready
  pods="$(oc get pods -n "$NAMESPACE" -l "app=$1" -o name 2>/dev/null)"
  [ -z "$pods" ] && { fail "no pods found for $name (selector app=$1)"; return; }
  for pod in $pods; do
    pod="${pod#pod/}"
    phase="$(oc get pod "$pod" -n "$NAMESPACE" -o jsonpath='{.status.phase}' 2>/dev/null)"
    ready="$(oc get pod "$pod" -n "$NAMESPACE" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)"
    if [ "$phase" = "Running" ] && [ "$ready" = "True" ]; then
      ok "$name pod $pod: Running/Ready"
    else
      fail "$name pod $pod: phase=$phase ready=${ready:-unknown}"
      oc logs "$pod" -n "$NAMESPACE" --tail=20 >&2 2>/dev/null || true
    fi
  done
}
check_workload "$APP_NAME" "$APP_NAME"
for dep in $DEPS; do
  oc get deployment "$dep" -n "$NAMESPACE" &>/dev/null || oc get statefulset "$dep" -n "$NAMESPACE" &>/dev/null \
    || { warn "$dep not deployed in '$NAMESPACE' (external/skipped) - skipping its checks"; continue; }
  check_workload "$dep" "$dep"
done

APP_POD="$(oc get pods -n "$NAMESPACE" -l "app=$APP_NAME" -o jsonpath='{.items[0].metadata.name}' 2>/dev/null)"
[ -z "$APP_POD" ] && warn "no app pod available - in-pod checks will be skipped"

# --- 9.2 Service accessibility ------------------------------------------------
echo "=== 9.2 Service Health Check ==="
SVC_IP="$(oc get service "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.clusterIP}' 2>/dev/null)"
SVC_PORT="$(oc get service "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.ports[0].port}' 2>/dev/null)"
if [ -z "$SVC_IP" ] || [ "$SVC_IP" = "None" ]; then
  fail "service '$APP_NAME' not found or headless"
else
  log "Service: $APP_NAME ($SVC_IP:$SVC_PORT)"
  if [ "$SKIP_POD_TESTS" != "true" ] && [ -n "$APP_POD" ]; then
    # The app image ships curl (Containerfile HEALTHCHECK); exec from the app pod
    CODE="$(oc exec "$APP_POD" -n "$NAMESPACE" -- \
      curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://$APP_NAME:$SVC_PORT/q/health" 2>/dev/null || echo 000)"
    [ "$CODE" = "200" ] && ok "in-cluster /q/health via service: HTTP 200" \
                       || fail "in-cluster service health check returned HTTP $CODE"
  else
    warn "skipping in-cluster service test (no app pod / --skip-pod-tests)"
  fi
fi

# --- 9.3 Route accessibility ----------------------------------------------------
echo "=== 9.3 Route Health Check ==="
ROUTE_URL="$ROUTE_URL_OVERRIDE"
if [ -z "$ROUTE_URL" ]; then
  ROUTE_HOST="$(oc get route "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.host}' 2>/dev/null)"
  [ -n "$ROUTE_HOST" ] && ROUTE_URL="https://$ROUTE_HOST"
fi
if [ -z "$ROUTE_URL" ]; then
  fail "no route found - application is not externally accessible"
else
  log "Route URL: $ROUTE_URL"
  CODE="$(http_code "$ROUTE_URL/q/health")"
  [ "$CODE" = "200" ] && ok "route /q/health: HTTP 200" || fail "route /q/health returned HTTP $CODE"
fi

# --- 9.4 Endpoint tests (graph-driven, static fallback) ---------------------------
echo "=== 9.4 Endpoint Testing ==="
# Graph-driven: find REST resource classes via rgctl, read their class-level
# @Path annotations, prefix with @ApplicationPath (/services).
declare -a API_PATHS=()
if command -v rgctl >/dev/null 2>&1 \
   && rgctl -f json gql "MATCH (n:Class) WHERE n.name LIKE '*Endpoint' RETURN n LIMIT 50" >/tmp/rgctl_eps.json 2>/dev/null \
   && grep -q '"node"' /tmp/rgctl_eps.json; then
  while IFS= read -r file; do
    base="$(grep -m1 '^@Path(' "$file" 2>/dev/null | sed 's/.*"\(.*\)".*/\1/')"
    [ -n "$base" ] && API_PATHS+=("/services$base")
  done < <(grep '"file":' /tmp/rgctl_eps.json | sed 's/.*: "//;s/",*//')
  rm -f /tmp/rgctl_eps.json
fi
[ ${#API_PATHS[@]} -eq 0 ] && { warn "rgctl graph unavailable - using static endpoint list"; API_PATHS=("/services/products" "/services/cart" "/services/orders"); }
log "REST resources under test: ${API_PATHS[*]} (from $(rgctl -f json metrics >/dev/null 2>&1 && echo 'rgctl graph' || echo 'static fallback'))"

if [ -n "$ROUTE_URL" ]; then
  for p in /q/health /index.html /coolstore.json; do
    CODE="$(http_code "$ROUTE_URL$p")"
    [ "$CODE" = "200" ] && ok "public $p: HTTP 200" || fail "public $p returned HTTP $CODE"
  done
  for p in "${API_PATHS[@]}"; do
    CODE="$(http_code "$ROUTE_URL$p")"
    case "$CODE" in
      200|401|403) ok "$p: HTTP $CODE (reachable$( [ "$CODE" != 200 ] && echo ', OIDC-guarded' ))";;
      *) fail "$p returned HTTP $CODE (expected 200/401/403)";;
    esac
  done
else
  warn "no route URL - skipping HTTP endpoint tests"
fi

# --- 9.5 Dependency connectivity from the app pod ---------------------------------
echo "=== 9.5 Dependency Connectivity Check ==="
if [ "$SKIP_POD_TESTS" != "true" ] && [ -n "$APP_POD" ]; then
  tcp_ok() { # tcp_ok <host> <port> <name> - curl telnet connect test (exit 0 = connected)
    oc exec "$APP_POD" -n "$NAMESPACE" -- \
      curl -s --connect-timeout 5 -m 6 "telnet://$1:$2" </dev/null &>/dev/null && return 0 || return 1
  }
  for dep in $DEPS; do
    oc get deployment "$dep" -n "$NAMESPACE" &>/dev/null || oc get statefulset "$dep" -n "$NAMESPACE" &>/dev/null \
      || { warn "$dep not in namespace - skipping"; continue; }
    case "$dep" in
      postgres)  tcp_ok postgres 5432 && ok "app -> postgres:5432 connected" || fail "app cannot reach postgres:5432";;
      amq-broker) tcp_ok amq-broker 5672 && ok "app -> amq-broker:5672 connected" || fail "app cannot reach amq-broker:5672";;
      keycloak)
        CODE="$(oc exec "$APP_POD" -n "$NAMESPACE" -- curl -s -o /dev/null -w '%{http_code}' --max-time 10 http://keycloak:8080/realms/eap 2>/dev/null || echo 000)"
        [ "$CODE" = "200" ] && ok "app -> keycloak realm 'eap': HTTP 200" || fail "keycloak realm check returned HTTP $CODE";;
    esac
  done
else
  warn "skipping dependency connectivity (no app pod / --skip-pod-tests)"
fi

# --- Summary -----------------------------------------------------------------------
echo
echo "========================================="
if [ "$FAILURES" -eq 0 ]; then
  echo "  ✓ HEALTH VERIFICATION PASSED ($NAMESPACE)"
  echo "========================================="
  exit 0
fi
echo "  ✗ HEALTH VERIFICATION FAILED: $FAILURES check(s) failed ($NAMESPACE)"
echo "========================================="
echo "Diagnostics: oc get events -n $NAMESPACE --sort-by=.lastTimestamp | tail -10"
echo "             oc logs -f deployment/$APP_NAME -n $NAMESPACE"
exit 1
