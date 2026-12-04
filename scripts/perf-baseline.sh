#!/usr/bin/env bash
# CoolStore Monolith — performance baseline on OpenShift (migration task 6.2)
#
# Measures: JVM startup time (Quarkus "started in X.XXXs" log line, target
# < 5s vs EAP 7.4 reference), RSS memory (oc adm top), and endpoint latency
# (avg/min/p95 over N samples).
#
# Usage: scripts/perf-baseline.sh [-n NAMESPACE] [--base-url URL] [--iterations N]
#                                 [--token TOKEN] [--output FILE]
set -euo pipefail

APP_NAME="coolstore-monolith"
NAMESPACE="${NAMESPACE:-coolstore}"
BASE_URL=""; ITERATIONS=20; TOKEN="${SMOKE_TOKEN:-}"; OUTPUT=""
STARTUP_TARGET=5.0          # seconds, migration plan target for Quarkus
EAP_STARTUP_REF=45.0        # EAP 7.4 WAR reference boot time (documented baseline)

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace) NAMESPACE="$2"; shift 2 ;;
    --base-url)     BASE_URL="$2"; shift 2 ;;
    --iterations)   ITERATIONS="$2"; shift 2 ;;
    --token)        TOKEN="$2"; shift 2 ;;
    --output)       OUTPUT="$2"; shift 2 ;;
    -h|--help)      grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)              echo "unknown option: $1" >&2; exit 2 ;;
  esac
done

command -v oc >/dev/null 2>&1 || { echo "oc CLI not found" >&2; exit 2; }
oc whoami >/dev/null 2>&1 || { echo "not logged into OpenShift" >&2; exit 2; }

[[ -n "$BASE_URL" ]] || BASE_URL="https://$(oc get route "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.host}' 2>/dev/null)"
[[ -n "$BASE_URL" && "$BASE_URL" != "https://" ]] || { echo "Route $APP_NAME not found in $NAMESPACE" >&2; exit 2; }

REPORT() { if [[ -n "$OUTPUT" ]]; then printf '%s\n' "$*" >> "$OUTPUT"; else printf '%s\n' "$*"; fi; }
[[ -n "$OUTPUT" ]] && : > "$OUTPUT"

########################################################################
# 1. Startup time (per pod, from Quarkus boot log)
########################################################################
PODS=$(oc get pods -n "$NAMESPACE" -l "app=$APP_NAME" -o name | sed 's|^pod/||')
STARTUP_SECS=()
for pod in $PODS; do
  line=$(oc logs "$pod" -n "$NAMESPACE" 2>/dev/null | grep -oE 'started in [0-9]+\.[0-9]+s' | head -1)
  if [[ "$line" =~ ([0-9]+\.[0-9]+)s ]]; then
    STARTUP_SECS+=("${BASH_REMATCH[1]}")
  fi
done

########################################################################
# 2. RSS memory
########################################################################
TOP_OUT=$(oc adm top pods -n "$NAMESPACE" -l "app=$APP_NAME" 2>/dev/null || true)

########################################################################
# 3. Endpoint latency
########################################################################
latency_stats() {  # $1 = URL, optional $2 = bearer
  local url="$1" auth=()
  [[ -n "${2:-}" ]] && auth=(-H "Authorization: Bearer $2")
  for _ in $(seq 1 "$ITERATIONS"); do
    curl -sk -o /dev/null -w '%{time_total}\n' --max-time 10 "${auth[@]}" "$url" 2>/dev/null || echo 10
  done | sort -n | awk -v n="$ITERATIONS" '
    {v[NR]=$1; sum+=$1}
    END {p95=v[int(n*0.95+0.5)]; printf "avg=%.0fms min=%.0fms p95=%.0fms max=%.0fms\n", sum/n*1000, v[1]*1000, p95*1000, v[n]*1000}'
}
LIVE_STATS=$(latency_stats "$BASE_URL/q/health/live")
if [[ -n "$TOKEN" ]]; then
  API_STATS=$(latency_stats "$BASE_URL/services/products" "$TOKEN")
else
  API_STATS="$(latency_stats "$BASE_URL/services/products") (unauthenticated 401 path)"
fi

########################################################################
# Report
########################################################################
REPORT "# Performance Baseline — $APP_NAME ($(date -u '+%Y-%m-%d %H:%M:%SZ'))"
REPORT ""
REPORT "## Startup time (target < ${STARTUP_TARGET}s, EAP 7.4 reference ~${EAP_STARTUP_REF}s)"
if [[ ${#STARTUP_SECS[@]} -gt 0 ]]; then
  for i in "${!STARTUP_SECS[@]}"; do
    pod=$(echo "$PODS" | sed -n "$((i+1))p")
    status="PASS"
    awk -v s="${STARTUP_SECS[$i]}" -v t="$STARTUP_TARGET" 'BEGIN{exit !(s<t)}' || status="FAIL (over target)"
    REPORT "- ${pod}: ${STARTUP_SECS[$i]}s — $status"
  done
else
  REPORT "- (no Quarkus startup line found in pod logs)"
fi
REPORT ""
REPORT "## Memory (RSS)"
[[ -n "$TOP_OUT" ]] && echo "$TOP_OUT" | while read -r l; do REPORT "$l"; done || REPORT "- (oc adm top unavailable)"
REPORT ""
REPORT "## Endpoint latency ($ITERATIONS samples)"
REPORT "- GET /q/health/live:    $LIVE_STATS"
REPORT "- GET /services/products: $API_STATS"
REPORT ""
REPORT "Note: compare against the EAP 7.4 WAR baseline recorded before migration."
