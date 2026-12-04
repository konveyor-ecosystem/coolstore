#!/usr/bin/env bash
# =============================================================================
# CoolStore OpenShift deployment (mig-deploy)
#
# Deploys the containerized Quarkus app and its dependencies (PostgreSQL,
# AMQ Broker/Artemis, Keycloak) to an OpenShift namespace following the
# mig-deploy safe order:
#   Secrets -> ConfigMap (Keycloak realm) -> dependencies (+PVC) -> app -> Route
# then waits for rollout, runs health verification and prints a report.
#
# Usage:
#   ./scripts/deploy.sh                              # deploy to coolstore-dev
#   ./scripts/deploy.sh -n my-ns --create-namespace  # new namespace
#   ./scripts/deploy.sh --dep-mode external          # app only, deps elsewhere
#   ./scripts/deploy.sh --skip-build                 # reuse pushed image
#   ./scripts/deploy.sh --image quay.io/me/coolstore:1.0
#   ./scripts/deploy.sh --no-verify                  # skip health checks
#
# Idempotent: safe to re-run. Existing Secrets are NEVER overwritten
# (rotation runbook: docs/migration-notes.md).
#
# Dependencies handled (from mig-containerize analysis, openshift/support-services.yml):
#   postgres   - StatefulSet + 10Gi PVC; schema migrations run in-app via
#                quarkus-flyway (migrate-at-start), so no migration job is applied
#   amq-broker - Artemis AMQP 1.0; the `orders` topic (MULTICAST) is auto-created
#                by Artemis address auto-creation on first attach - no topic setup
#   keycloak   - OIDC IdP, realm `eap` imported from realm-export.json
# Helm/Operator installs for dependencies are documented in
# docs/deployment-report.md (this script supports yaml|external modes).
# =============================================================================
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

NAMESPACE="coolstore-dev"
CREATE_NAMESPACE="false"
DEP_MODE="yaml"            # yaml | external | helm | operator
SKIP_DEPS=""
SKIP_BUILD="false"
IMAGE_OVERRIDE=""
RUN_VERIFY="true"
ROLLOUT_TIMEOUT="300s"
APP_NAME="coolstore"
SECRET_NAME="coolstore-secrets"
ALL_DEPS=(postgres amq-broker keycloak)

usage() { sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
log()  { printf '[deploy] %s\n' "$*"; }
ok()   { printf '[deploy] ✓ %s\n' "$*"; }
warn() { printf '[deploy] ⚠ %s\n' "$*" >&2; }
die()  { printf '[deploy] ERROR: %s\n' "$*" >&2; exit 1; }
gen_pw() { openssl rand -base64 24 2>/dev/null | tr -d '\n' || tr -dc 'A-Za-z0-9' </dev/urandom | head -c 32; }

while [ $# -gt 0 ]; do
  case "$1" in
    -n|--namespace) NAMESPACE="${2:?}"; shift 2;;
    --create-namespace) CREATE_NAMESPACE="true"; shift;;
    --dep-mode) DEP_MODE="${2:?}"; shift 2;;
    --skip-dep) SKIP_DEPS="$SKIP_DEPS,${2:?}"; shift 2;;
    --skip-build) SKIP_BUILD="true"; shift;;
    --image) IMAGE_OVERRIDE="${2:?}"; shift 2;;
    --no-verify) RUN_VERIFY="false"; shift;;
    --timeout) ROLLOUT_TIMEOUT="${2:?}"; shift 2;;
    -h|--help) usage;;
    *) die "unknown option: $1 (see --help)";;
  esac
done

# --- Step 1: prerequisites --------------------------------------------------
command -v oc >/dev/null 2>&1 \
  || die "oc CLI not found. Install the OpenShift CLI, then: oc login <cluster-url>"
oc whoami &>/dev/null \
  || die "Not logged into an OpenShift cluster. Run: oc login <cluster-url>"
for f in Containerfile openshift/deployment.yml openshift/support-services.yml realm-export.json; do
  [ -f "$REPO_ROOT/$f" ] || die "Containerization artifact missing: $f (run mig-containerize first)"
done

HAS_GRAPH="false"
if rgctl -f json gql "MATCH (n:Class) WHERE n.name LIKE '*Endpoint' RETURN n LIMIT 1" >/dev/null 2>&1; then
  HAS_GRAPH="true"; ok "rgctl index ready - endpoint testing will use graph data"
else
  warn "No rgctl index - verify-deployment.sh falls back to static endpoints (run: rgctl discover .)"
fi

ok "Logged into OpenShift as: $(oc whoami)"
ok "Cluster: $(oc whoami --show-server)"

# --- Step 2: namespace -------------------------------------------------------
if oc get namespace "$NAMESPACE" &>/dev/null; then
  ok "Namespace '$NAMESPACE' exists"
elif [ "$CREATE_NAMESPACE" = "true" ]; then
  oc new-project "$NAMESPACE" >/dev/null
  ok "Created namespace '$NAMESPACE'"
else
  die "Namespace '$NAMESPACE' does not exist. Re-run with --create-namespace, or: oc new-project $NAMESPACE"
fi

# --- Steps 3-5: dependencies -------------------------------------------------
case "$DEP_MODE" in
  yaml|external) ;;
  helm|operator) die "dep-mode '$DEP_MODE' is documented but not automated - see 'Dependency installation options' in docs/deployment-report.md";;
  *) die "invalid --dep-mode: $DEP_MODE (yaml|external)";;
esac

is_skipped() { case ",$SKIP_DEPS," in *",$1,"*) return 0;; *) return 1;; esac; }
log "Dependency check in namespace '$NAMESPACE':"
DEPLOY_DEPS=()
for dep in "${ALL_DEPS[@]}"; do
  if is_skipped "$dep"; then
    warn "Skipping $dep (--skip-dep) - ensure its endpoint is wired in ConfigMap/Secret"
  elif oc get deployment "$dep" -n "$NAMESPACE" &>/dev/null || oc get statefulset "$dep" -n "$NAMESPACE" &>/dev/null; then
    ok "Found existing: $dep (leaving untouched)"
  elif [ "$DEP_MODE" = "external" ]; then
    warn "$dep not in cluster - external mode: point DB_/AMQP_/OIDC_* at your managed service (ConfigMap coolstore-config + Secret $SECRET_NAME)"
  else
    log "Missing: $dep - will deploy from openshift/support-services.yml"
    DEPLOY_DEPS+=("$dep")
  fi
done

# --- Step 6: build and push container image ----------------------------------
FULL_IMAGE=""
if [ "$SKIP_BUILD" != "true" ] && [ -z "$IMAGE_OVERRIDE" ]; then
  BUILD_CMD=""
  command -v podman >/dev/null 2>&1 && BUILD_CMD="podman"
  [ -z "$BUILD_CMD" ] && command -v docker >/dev/null 2>&1 && BUILD_CMD="docker"
  [ -n "$BUILD_CMD" ] || die "Neither podman nor docker found (or pass --skip-build / --image)"

  REGISTRY="$(oc get route default-route -n openshift-image-registry -o jsonpath='{.spec.host}' 2>/dev/null || true)"
  [ -z "$REGISTRY" ] && REGISTRY="image-registry.openshift-image-registry.svc:5000"
  FULL_IMAGE="$REGISTRY/$NAMESPACE/$APP_NAME:latest"

  log "Building image: $FULL_IMAGE"
  "$BUILD_CMD" build -t "$FULL_IMAGE" -f "$REPO_ROOT/Containerfile" "$REPO_ROOT" \
    || die "Image build failed"

  log "Pushing image to registry: $REGISTRY"
  "$BUILD_CMD" login -u "$(oc whoami)" -p "$(oc whoami -t)" "$REGISTRY" >/dev/null 2>&1 \
    || die "Registry login failed"
  "$BUILD_CMD" push "$FULL_IMAGE" || die "Image push failed"
  ok "Image built and pushed"
else
  [ -n "$IMAGE_OVERRIDE" ] && log "Using image override: $IMAGE_OVERRIDE" \
                          || log "Skipping image build (--skip-build)"
fi

# --- Step 7: deploy manifests (safe order) ------------------------------------
# 7.1 Secrets first (required by every workload). Generate if missing; never
#     overwrite existing values (rotation runbook: docs/migration-notes.md).
if oc get secret "$SECRET_NAME" -n "$NAMESPACE" &>/dev/null; then
  ok "Secret '$SECRET_NAME' already exists - keeping current values"
else
  # Usernames are fixed: they must match POSTGRESQL_USER / AMQ_USER in
  # support-services.yml and AMQP_USERNAME in ConfigMap coolstore-config.
  DB_PASSWORD="$(gen_pw)"; AMQP_PASSWORD="$(gen_pw)"; KC_ADMIN_PASSWORD="$(gen_pw)"
  oc create secret generic "$SECRET_NAME" -n "$NAMESPACE" \
    --from-literal=DB_USERNAME=coolstore \
    --from-literal=DB_PASSWORD="$DB_PASSWORD" \
    --from-literal=AMQP_PASSWORD="$AMQP_PASSWORD" \
    --from-literal=KC_ADMIN_PASSWORD="$KC_ADMIN_PASSWORD" >/dev/null
  ok "Created secret '$SECRET_NAME' with generated credentials (view: oc get secret $SECRET_NAME -n $NAMESPACE -o yaml)"
fi

# 7.2 Keycloak realm ConfigMap (upsert from the real realm-export.json; must
#     exist before Keycloak pods start - support-services.yml no longer ships a placeholder)
oc create configmap keycloak-realm -n "$NAMESPACE" \
  --from-file=realm-export.json="$REPO_ROOT/realm-export.json" \
  --dry-run=client -o yaml | oc apply -f - >/dev/null
ok "Keycloak realm ConfigMap applied (realm 'eap')"

# 7.3 Dependencies (includes the PostgreSQL PVC via volumeClaimTemplates)
if [ "${#DEPLOY_DEPS[@]}" -gt 0 ]; then
  log "Deploying dependencies: ${DEPLOY_DEPS[*]}"
  oc apply -f "$REPO_ROOT/openshift/support-services.yml" -n "$NAMESPACE" >/dev/null
  # 7.3.1 wait for dependencies before starting the app
  for dep in "${DEPLOY_DEPS[@]}"; do
    if oc get statefulset "$dep" -n "$NAMESPACE" &>/dev/null; then
      KIND="statefulset"
    else
      KIND="deployment"
    fi
    log "Waiting for $dep to be ready..."
    oc rollout status "$KIND/$dep" -n "$NAMESPACE" --timeout="$ROLLOUT_TIMEOUT" >/dev/null \
      || die "$dep failed to roll out - check: oc describe $KIND/$dep -n $NAMESPACE; oc logs -n $NAMESPACE -l app=$dep --tail=50"
    ok "$dep is ready"
  done
else
  log "No new dependencies to deploy"
fi

# 7.4 Application: ConfigMap + Deployment + Service + Route (secret-free since
#     mig-deploy refactor, so re-applies cannot clobber credentials)
oc apply -f "$REPO_ROOT/openshift/deployment.yml" -n "$NAMESPACE" >/dev/null
ok "Application manifests applied"
if [ -n "$IMAGE_OVERRIDE" ]; then
  oc set image "deployment/$APP_NAME" "$APP_NAME=$IMAGE_OVERRIDE" -n "$NAMESPACE" >/dev/null
  ok "Deployment image set to: $IMAGE_OVERRIDE"
fi

# --- Step 8: wait for the application rollout ---------------------------------
log "Waiting for application rollout (timeout $ROLLOUT_TIMEOUT)..."
if ! oc rollout status "deployment/$APP_NAME" -n "$NAMESPACE" --timeout="$ROLLOUT_TIMEOUT"; then
  warn "Deployment failed to roll out. Diagnostics:"
  oc get pods -n "$NAMESPACE" -l "app=$APP_NAME" >&2 || true
  oc logs -n "$NAMESPACE" -l "app=$APP_NAME" --tail=50 >&2 || true
  die "rollout failed - rollback with: oc rollout undo deployment/$APP_NAME -n $NAMESPACE"
fi
ok "Deployment '$APP_NAME' rolled out successfully"

# --- Step 9: comprehensive health verification ---------------------------------
if [ "$RUN_VERIFY" = "true" ]; then
  if [ -x "$REPO_ROOT/scripts/verify-deployment.sh" ]; then
    "$REPO_ROOT/scripts/verify-deployment.sh" -n "$NAMESPACE" || \
      die "health verification failed - see output above; rollback: oc rollout undo deployment/$APP_NAME -n $NAMESPACE"
  else
    warn "scripts/verify-deployment.sh not found/executable - skipping verification"
  fi
fi

# --- Step 10: deployment report -------------------------------------------------
ROUTE_HOST="$(oc get route "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.host}' 2>/dev/null || true)"
ROUTE_URL=""
[ -n "$ROUTE_HOST" ] && ROUTE_URL="https://$ROUTE_HOST"
[ -z "$FULL_IMAGE" ] && FULL_IMAGE="$IMAGE_OVERRIDE"
[ -z "$FULL_IMAGE" ] && FULL_IMAGE="$(oc get deployment "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.template.spec.containers[0].image}')"

echo
echo "========================================="
echo "  DEPLOYMENT REPORT"
echo "========================================="
echo "Cluster:    $(oc whoami --show-server)"
echo "Namespace:  $NAMESPACE"
echo "Deployed by $(oc whoami) at $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
echo "--- Application ---"
echo "Deployment: $APP_NAME"
echo "Replicas:   $(oc get deployment "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.status.readyReplicas}')/$(oc get deployment "$APP_NAME" -n "$NAMESPACE" -o jsonpath='{.spec.replicas}') ready"
echo "Image:      $FULL_IMAGE"
[ -n "$ROUTE_URL" ] && { echo "--- External access ---"; echo "URL:        $ROUTE_URL"; }
echo "--- Dependencies ---"
for dep in "${ALL_DEPS[@]}"; do
  STATUS="$(oc get deployment "$dep" -n "$NAMESPACE" -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null)"
  [ -z "$STATUS" ] && STATUS="$(oc get statefulset "$dep" -n "$NAMESPACE" -o jsonpath='{.status.readyReplicas}' 2>/dev/null)"
  echo "  $dep: ${STATUS:-not managed by this deploy}"
done
echo "========================================="
echo "  ✓ DEPLOYMENT COMPLETE"
echo "========================================="
echo "Next steps:"
echo "  - Monitor logs:  oc logs -f deployment/$APP_NAME -n $NAMESPACE"
echo "  - Check metrics: oc adm top pods -n $NAMESPACE"
echo "  - Rollback:      oc rollout undo deployment/$APP_NAME -n $NAMESPACE"
[ -n "$ROUTE_URL" ] && echo "  - Application:   $ROUTE_URL"
