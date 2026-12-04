#!/usr/bin/env bash
# CoolStore Monolith — OpenShift deployment (MigIQ Phase 6, mig-deploy skill)
#
# Implements the mig-deploy workflow:
#   1. prerequisites        (oc login, containerization artifacts, rgctl index)
#   2. namespace            (create if missing)
#   3. dependency detection (from openshift/support-services.yml)
#   4. dependency check     (existing vs missing in cluster)
#   5. deploy dependencies  (missing ones, in safe order, wait for ready)
#   6. build + push image   (podman/docker -> internal registry)
#   7. ordered manifest apply (Secret -> ConfigMaps -> deps -> app -> Route)
#   8. rollout wait
#   9. health verification  (delegates to scripts/verify-deployment.sh)
#  10. deployment report
#
# Usage:
#   scripts/deploy.sh [-n NAMESPACE] [--image-tag TAG] [--secrets-file FILE]
#                     [--skip-build] [--skip-deps] [--skip-verify] [--dry-run]
#
# Examples:
#   scripts/deploy.sh                                   # full deploy to 'coolstore'
#   scripts/deploy.sh -n coolstore-prod --secrets-file /etc/coolstore/secrets.env
#   scripts/deploy.sh --skip-build                      # image built by Tekton pipeline
#   scripts/deploy.sh --dry-run                         # print plan only, touch nothing
#
# Secrets: if Secret 'coolstore-secrets' does not exist it is created from
# openshift/secret-template.yml with randomly generated values (dev/test), or
# with values from --secrets-file (KEY=VALUE lines). Real credentials are never
# committed. To use external/managed dependencies instead, see --skip-deps and
# update the coolstore-config ConfigMap accordingly.
set -euo pipefail

APP_NAME="coolstore-monolith"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
MANIFEST_DIR="$REPO_ROOT/openshift"

NAMESPACE="${NAMESPACE:-coolstore}"
IMAGE_TAG="${IMAGE_TAG:-latest}"
SECRETS_FILE="${SECRETS_FILE:-}"
SKIP_BUILD=false
SKIP_DEPS=false
SKIP_VERIFY=false
DRY_RUN=false
HAS_GRAPH=false

TMP_FILES=()
cleanup() { [[ ${#TMP_FILES[@]} -gt 0 ]] && rm -f "${TMP_FILES[@]}"; }
trap cleanup EXIT

log()  { printf '\033[1;34m[deploy]\033[0m %s\n' "$*"; }
ok()   { printf '  \033[1;32m✓\033[0m %s\n' "$*"; }
warn() { printf '  \033[1;33m⚠\033[0m %s\n' "$*"; }
die()  { printf '  \033[1;31m✗\033[0m %s\n' "$*" >&2; exit 1; }

# DRY_RUN-aware runner (quotes are preserved when echoed)
run() {
  if $DRY_RUN; then
    local out="  +"
    local a; for a in "$@"; do out+=" $(printf '%q' "$a")"; done
    printf '%s\n' "$out"
  else
    "$@"
  fi
}

rand_str() { { tr -dc 'A-Za-z0-9' </dev/urandom || true; } | head -c "${1:-24}"; }

# Extract the Nth (0-based) YAML document from a multi-doc file (split on '^---')
extract_yaml_doc() {
  awk -v target="$2" 'BEGIN{doc=0} /^---[[:space:]]*$/{doc++; next} doc==target{print}' "$1"
}

usage() {
  sed -n 's/^# \{0,1\}//p' "$0" | sed -n '2,30p'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--namespace)  NAMESPACE="$2"; shift 2 ;;
    --image-tag)     IMAGE_TAG="$2"; shift 2 ;;
    --secrets-file)  SECRETS_FILE="$2"; shift 2 ;;
    --skip-build)    SKIP_BUILD=true; shift ;;
    --skip-deps)     SKIP_DEPS=true; shift ;;
    --skip-verify)   SKIP_VERIFY=true; shift ;;
    --dry-run)       DRY_RUN=true; shift ;;
    -h|--help)       usage; exit 0 ;;
    *)               die "unknown option: $1 (see --help)" ;;
  esac
done

cd "$REPO_ROOT"

########################################################################
# Step 1 — verify prerequisites
########################################################################
log "Step 1: verifying prerequisites"

for f in Containerfile openshift/deployment.yml openshift/support-services.yml \
         openshift/secret-template.yml realm-export.json; do
  [[ -f "$f" ]] || die "containerization artifact missing: $f (run mig-containerize first)"
done
ok "containerization artifacts present (Containerfile, openshift/, realm-export.json)"

if ! $DRY_RUN; then
  command -v oc >/dev/null 2>&1 || die "oc CLI not found — install it and run: oc login <cluster-url>"
  oc whoami >/dev/null 2>&1 || die "not logged into OpenShift — run: oc login <cluster-url>"
  ok "logged into OpenShift as $(oc whoami) ($(oc whoami --show-server))"
else
  warn "dry-run: skipping oc login check"
fi

if command -v rgctl >/dev/null 2>&1 && rgctl -f json metrics --pagerank >/dev/null 2>&1; then
  HAS_GRAPH=true
  ok "rgctl graph index available (verify-deployment.sh can use live endpoint queries)"
else
  warn "no rgctl index — endpoint tests use graph-derived defaults baked into verify-deployment.sh"
fi

########################################################################
# Step 2 — namespace
########################################################################
log "Step 2: ensuring namespace '$NAMESPACE'"
if ! $DRY_RUN; then
  if oc get namespace "$NAMESPACE" >/dev/null 2>&1; then
    ok "namespace exists"
  else
    oc new-project "$NAMESPACE" >/dev/null
    ok "created namespace"
  fi
else
  run oc new-project "$NAMESPACE"
fi

########################################################################
# Step 3 — detect application dependencies
########################################################################
log "Step 3: detecting application dependencies (openshift/support-services.yml)"
DEP_RESOURCES=()
while read -r kind name; do
  [[ -n "${kind:-}" ]] || continue
  DEP_RESOURCES+=("${kind}/${name}")
done < <(awk '/^kind: (Deployment|StatefulSet)$/{k=$2}
              /^  name:/ {if (k != "") {print k, $2; k=""}}' "$MANIFEST_DIR/support-services.yml")

if [[ ${#DEP_RESOURCES[@]} -eq 0 ]]; then
  warn "no dependencies detected"
else
  for res in "${DEP_RESOURCES[@]}"; do
    case "$res" in
      *postgres*) kind_desc="database" ;;
      *keycloak*) kind_desc="identity provider" ;;
      *amq*|*kafka*) kind_desc="message broker" ;;
      *redis*) kind_desc="cache" ;;
      *) kind_desc="service" ;;
    esac
    echo "  - $res ($kind_desc)"
  done
fi

########################################################################
# Step 4 — check existing dependencies in cluster
########################################################################
log "Step 4: checking dependencies in namespace '$NAMESPACE'"
MISSING=()
if ! $DRY_RUN; then
  for res in "${DEP_RESOURCES[@]}"; do
    if oc get "$res" -n "$NAMESPACE" >/dev/null 2>&1; then
      ok "found existing: $res"
    else
      MISSING+=("$res")
      echo "  ✗ missing: $res"
    fi
  done
else
  MISSING=("${DEP_RESOURCES[@]}")
fi

########################################################################
# Step 5 — deploy missing dependencies
########################################################################
if $SKIP_DEPS; then
  log "Step 5: --skip-deps — assuming external/managed dependencies"
  warn "ensure coolstore-secrets and coolstore-config point at your external services"
elif [[ ${#MISSING[@]} -gt 0 ]]; then
  log "Step 5: deploying missing dependencies: ${MISSING[*]}"
  # Helm chart / Operator alternatives are documented in docs/deployment-report.md;
  # the generated YAML is the default (dev/test) path.
  run oc apply -f "$MANIFEST_DIR/support-services.yml" -n "$NAMESPACE"
  if ! $DRY_RUN; then
    for res in "${MISSING[@]}"; do
      name="${res#*/}"
      log "waiting for $res to be ready..."
      if oc wait --for=condition=ready pod -l "app=$name" -n "$NAMESPACE" --timeout=300s >/dev/null 2>&1; then
        ok "$res ready"
      else
        warn "$res not ready within 300s — continuing (app readiness will re-check)"
      fi
    done
  fi
else
  log "Step 5: all dependencies already present"
fi

########################################################################
# Step 6 — build and push container image
########################################################################
log "Step 6: container image"
if ! $DRY_RUN; then
  REGISTRY="$(oc get route default-route -n openshift-image-registry -o jsonpath='{.spec.host}' 2>/dev/null || true)"
  REGISTRY="${REGISTRY:-image-registry.openshift-image-registry.svc:5000}"
else
  REGISTRY="image-registry.openshift-image-registry.svc:5000"
fi
FULL_IMAGE="$REGISTRY/$NAMESPACE/$APP_NAME:$IMAGE_TAG"

if $SKIP_BUILD; then
  warn "skip-build: assuming $FULL_IMAGE already exists (e.g. built by openshift/pipeline.yml)"
else
  BUILD_CMD=""
  if $DRY_RUN; then
    BUILD_CMD="podman"
  else
    command -v podman >/dev/null 2>&1 && BUILD_CMD="podman"
    [[ -z "$BUILD_CMD" ]] && command -v docker >/dev/null 2>&1 && BUILD_CMD="docker"
    [[ -z "$BUILD_CMD" ]] && die "neither podman nor docker found (or use --skip-build)"
  fi
  log "building $FULL_IMAGE with $BUILD_CMD"
  run "$BUILD_CMD" build -t "$FULL_IMAGE" -f Containerfile .
  if ! $DRY_RUN; then
    log "logging into registry and pushing"
    "$BUILD_CMD" login -u "$(oc whoami)" -p "$(oc whoami -t)" "$REGISTRY" >/dev/null 2>&1 \
      || die "registry login failed"
    "$BUILD_CMD" push "$FULL_IMAGE" || die "image push failed"
    ok "image pushed: $FULL_IMAGE"
  fi
fi

########################################################################
# Step 7 — apply manifests in safe order
# (Secret -> ConfigMaps -> [PVCs/dependencies above] -> app -> Route)
# NOTE: individual, ordered applies are used instead of `oc apply -k` so a
# rendered Secret with real values is never overwritten by the CHANGE_ME
# placeholders in openshift/secret-template.yml.
########################################################################
log "Step 7: applying manifests in safe order"

# 7.1 Secret
if ! $DRY_RUN && oc get secret coolstore-secrets -n "$NAMESPACE" >/dev/null 2>&1; then
  ok "Secret coolstore-secrets exists — leaving untouched"
else
  SECRET_FILE="$(mktemp "${TMPDIR:-/tmp}/coolstore-secrets.XXXXXX.yaml")"
  TMP_FILES+=("$SECRET_FILE"); chmod 600 "$SECRET_FILE"

  db_user="coolstore"; amq_user="coolstore"
  db_pass=""; amq_pass=""; kc_pass=""
  if [[ -n "$SECRETS_FILE" ]]; then
    [[ -f "$SECRETS_FILE" ]] || die "secrets file not found: $SECRETS_FILE"
    while IFS='=' read -r k v; do
      case "$k" in
        QUARKUS_DATASOURCE_USERNAME) db_user="$v" ;;
        QUARKUS_DATASOURCE_PASSWORD) db_pass="$v" ;;
        AMQP_USERNAME)               amq_user="$v" ;;
        AMQP_PASSWORD)               amq_pass="$v" ;;
        KEYCLOAK_ADMIN_PASSWORD)     kc_pass="$v" ;;
      esac
    done < <(grep -Ev '^\s*(#|$)' "$SECRETS_FILE")
  fi
  # Random fallbacks for anything not provided. db_user must stay 'coolstore'
  # to match POSTGRESQL_USER in openshift/support-services.yml.
  [[ -z "$db_pass"  ]] && db_pass="$(rand_str 24)"
  [[ -z "$amq_pass" ]] && amq_pass="$(rand_str 24)"
  [[ -z "$kc_pass"  ]] && kc_pass="$(rand_str 24)"

  {
    printf 'apiVersion: v1\nkind: Secret\nmetadata:\n  name: coolstore-secrets\n'
    printf '  namespace: %s\ntype: Opaque\nstringData:\n' "$NAMESPACE"
    printf '  QUARKUS_DATASOURCE_USERNAME: "%s"\n' "$db_user"
    printf '  QUARKUS_DATASOURCE_PASSWORD: "%s"\n' "$db_pass"
    printf '  AMQP_USERNAME: "%s"\n' "$amq_user"
    printf '  AMQP_PASSWORD: "%s"\n' "$amq_pass"
    printf '  KEYCLOAK_ADMIN_PASSWORD: "%s"\n' "$kc_pass"
  } > "$SECRET_FILE"

  if [[ -n "$SECRETS_FILE" ]]; then
    ok "creating Secret coolstore-secrets from $SECRETS_FILE"
  else
    warn "generating random credentials for Secret coolstore-secrets (dev/test)"
    warn "retrieve them later with: oc extract secret/coolstore-secrets -n $NAMESPACE --to=-"
  fi
  run oc apply -f "$SECRET_FILE" -n "$NAMESPACE"
fi

# 7.2 ConfigMap coolstore-config (doc 1 of secret-template.yml; doc 0 is the Secret)
CM_FILE="$(mktemp "${TMPDIR:-/tmp}/coolstore-config.XXXXXX.yaml")"
TMP_FILES+=("$CM_FILE")
extract_yaml_doc "$MANIFEST_DIR/secret-template.yml" 1 > "$CM_FILE"
ok "applying ConfigMap coolstore-config (JDBC URL, Keycloak/AMQP endpoints)"
run oc apply -f "$CM_FILE" -n "$NAMESPACE"

# 7.3 keycloak-realm ConfigMap (normally kustomize-generated; rendered here for ordered apply)
KC_CM_FILE="$(mktemp "${TMPDIR:-/tmp}/keycloak-realm.XXXXXX.yaml")"
TMP_FILES+=("$KC_CM_FILE")
{
  printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: keycloak-realm\n'
  printf '  namespace: %s\ndata:\n  realm-export.json: |\n' "$NAMESPACE"
  sed 's/^/    /' "$REPO_ROOT/realm-export.json"
} > "$KC_CM_FILE"
ok "applying ConfigMap keycloak-realm (from realm-export.json)"
run oc apply -f "$KC_CM_FILE" -n "$NAMESPACE"

# 7.4 Dependencies were applied in Step 5; PVCs ride on the PostgreSQL
#     StatefulSet volumeClaimTemplates; no ServiceAccount manifest is needed
#     (workloads run under the namespace default SA, restricted-v2 compatible).

# 7.5 Application (Deployment + Service + Route)
ok "applying application manifests (deployment.yml: Deployment, Service, Route)"
run oc apply -f "$MANIFEST_DIR/deployment.yml" -n "$NAMESPACE"

# 7.6 Pin the image reference to the registry/tag built above
ok "setting image: $APP_NAME=$FULL_IMAGE"
run oc set image "deployment/$APP_NAME" "$APP_NAME=$FULL_IMAGE" -n "$NAMESPACE"

########################################################################
# Step 8 — wait for rollout
########################################################################
log "Step 8: waiting for deployment/$APP_NAME rollout (timeout 300s)"
if $DRY_RUN; then
  run oc rollout status "deployment/$APP_NAME" -n "$NAMESPACE" --timeout=300s
else
  if ! oc rollout status "deployment/$APP_NAME" -n "$NAMESPACE" --timeout=300s; then
    warn "rollout failed — pod status:"
    oc get pods -n "$NAMESPACE" -l "app=$APP_NAME" || true
    warn "recent logs:"
    oc logs -n "$NAMESPACE" -l "app=$APP_NAME" --tail=50 || true
    die "deployment failed to roll out (rollback: oc rollout undo deployment/$APP_NAME -n $NAMESPACE)"
  fi
  ok "deployment rolled out successfully"
fi

########################################################################
# Step 9 — comprehensive health verification
########################################################################
if $SKIP_VERIFY; then
  log "Step 9: --skip-verify — skipping health checks"
elif $DRY_RUN; then
  log "Step 9: would run scripts/verify-deployment.sh -n $NAMESPACE"
else
  log "Step 9: comprehensive health verification"
  "$SCRIPT_DIR/verify-deployment.sh" -n "$NAMESPACE" \
    || die "health verification failed — see output above"
fi

########################################################################
# Step 10 — deployment report
########################################################################
log "Step 10: deployment report"
if ! $DRY_RUN; then
  ROUTE_HOST="$(oc get route "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.host}' 2>/dev/null || true)"
  ROUTE_URL="https://${ROUTE_HOST:-<route-pending>}"
  REPLICAS="$(oc get deployment "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.status.readyReplicas}/{.spec.replicas}')"
  IMAGE="$(oc get deployment "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.containers[0].image}')"
else
  ROUTE_URL="https://<route-host>"; REPLICAS="2/2"; IMAGE="$FULL_IMAGE"
fi
cat <<EOF

=========================================
  DEPLOYMENT REPORT — $APP_NAME
=========================================
Cluster:    $(! $DRY_RUN && oc whoami --show-server || echo '<dry-run>')
Namespace:  $NAMESPACE
Deployed:   $(date -u '+%Y-%m-%d %H:%M:%SZ')
Image:      $IMAGE
Replicas:   $REPLICAS ready
Route:      $ROUTE_URL

Rollback:   oc rollout undo deployment/$APP_NAME -n $NAMESPACE
Logs:       oc logs -f deployment/$APP_NAME -n $NAMESPACE
Events:     oc get events -n "$NAMESPACE" --sort-by='.lastTimestamp' | tail -10

=========================================
  ✓ DEPLOYMENT COMPLETE
=========================================
Next steps:
  - E2E smoke test:  scripts/smoke-test.sh -n $NAMESPACE
  - Health re-check: scripts/verify-deployment.sh -n $NAMESPACE
  - Performance:     scripts/perf-baseline.sh -n $NAMESPACE
EOF
