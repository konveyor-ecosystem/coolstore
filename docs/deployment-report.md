# Deployment Report: CoolStore → OpenShift (mig-deploy)

**Stage**: mig-deploy (Containerization & OpenShift Deployment, task group 5)
**Branch**: `konveyor/migration-1796390398`
**Date**: 2026-12-04

## Executive Summary

This stage produced the complete deployment automation for the containerized
CoolStore Quarkus application and its dependencies (PostgreSQL, AMQ Broker,
Keycloak) on OpenShift 4.x, following the mig-deploy workflow: prerequisite
verification → namespace → dependency management → image build/push → ordered
manifest deployment → rollout wait → comprehensive health verification →
deployment report.

**Execution status**: the deployment automation was authored and validated
offline; it was **not executed against a live cluster** because the migration
environment has no `oc` CLI or cluster access (same constraint the
containerization stage hit with image builds — see
`docs/containerization-report.md` "Known Issues"). Run `scripts/deploy.sh`
against a real cluster to execute the deployment; the script fails fast with a
clear message if prerequisites are missing.

## Artifacts Produced (this stage)

| File | Purpose |
|---|---|
| `scripts/deploy.sh` | One-command, idempotent deployment: prerequisites, namespace, dependency handling, image build/push, safe-order manifest apply, rollout wait, verification, runtime report |
| `scripts/verify-deployment.sh` | Standalone health verification (skill step 9): pods, service, route, graph-driven endpoint tests, dependency connectivity |
| `docs/deployment-report.md` | This report (skill step 10) |
| `openshift/secret-template.yml` | Secret reference template (moved out of `deployment.yml` so re-applies cannot overwrite credentials) |
| `openshift/deployment.yml` | Secret doc removed (see manifest changes below) |
| `openshift/support-services.yml` | Realm ConfigMap placeholder removed (deploy script upserts real `realm-export.json`) |
| `openshift/pipeline.yml` | Tekton deploy task now creates the realm ConfigMap from source |
| `openshift/kustomization.yml` | Documents imperative prerequisites (secret + realm ConfigMap) |

## Prerequisites Verified (skill step 1)

| Requirement | Status |
|---|---|
| Containerization artifacts (`Containerfile`, `openshift/*.yml`) | ✅ present (mig-containerize output) |
| OpenShift cluster access (`oc whoami`) | ⛔ not possible offline — `scripts/deploy.sh` enforces this check and fails fast |
| rgctl index (recommended) | ✅ rebuilt via `rgctl discover . --with-cfg --with-security --with-taint --with-harmonic` (16.8s, 1330 files); `.rgctl/` is gitignored |

## Dependency Analysis (skill steps 3–5)

Dependencies detected from the containerization report and
`openshift/support-services.yml`:

| Dependency | Kind | Manifest | Exists check | Handling |
|---|---|---|---|---|
| PostgreSQL 15 | StatefulSet + 10Gi PVC | `support-services.yml` | `oc get statefulset/postgres` | Deploy YAML (default) |
| AMQ Broker (Artemis, AMQP 1.0) | Deployment | `support-services.yml` | `oc get deployment/amq-broker` | Deploy YAML (default) |
| Keycloak 20.0.5 (realm `eap`) | Deployment + realm ConfigMap | `support-services.yml` | `oc get deployment/keycloak` | Deploy YAML (default) |

**Special handling** (per skill):
- **Database schema**: no `database-migration-job.yaml` is needed — the app runs
  Flyway at startup (`quarkus.flyway.migrate-at-start=true`, V1_1/V1_2).
- **Messaging topics**: no topic manifest is needed — Artemis auto-creates the
  `orders` topic (MULTICAST) on first attach.
- **Realm import**: `keycloak-realm` ConfigMap is upserted from the real
  `realm-export.json` (no secrets in it, verified by migration stage) *before*
  Keycloak pods start.

**Dependency installation options** (skill step 5) implemented by
`scripts/deploy.sh --dep-mode`:
- `yaml` (default): apply `openshift/support-services.yml` — quick, dev/test.
- `external`: skip deployment; wire `DB_*`/`AMQP_*`/`OIDC_*` in ConfigMap
  `coolstore-config` and Secret `coolstore-secrets` to managed services.
- `helm` / `operator`: not automated by the script (fails fast with a pointer
  here). Production guidance: managed PostgreSQL (Crunchy operator / DBaaS),
  RH-SSO in production mode, AMQ Broker operator with a broker cluster —
  then pass `--dep-mode external`.
- Per-dependency opt-out: `--skip-dep postgres|amq-broker|keycloak`.

## Deployment Procedure (skill steps 6–8)

```bash
oc login <cluster-url>
./scripts/deploy.sh                      # everything below, in order:
```

1. **Prerequisites**: `oc` present + logged in; containerization artifacts and
   `realm-export.json` present; rgctl index (optional, enables endpoint tests).
2. **Namespace**: default `coolstore-dev`; `--create-namespace` to create.
3. **Dependencies**: existence check; missing ones deployed from
   `support-services.yml` and awaited (`oc rollout status`, 300s default).
4. **Image build/push**: registry from `default-route` (fallback internal
   service name), build via podman/docker (or `--skip-build` / `--image REF`).
5. **Ordered apply** (skill's safe order):
   Secrets → realm ConfigMap → dependencies (+PVC) → application
   (ConfigMap + Deployment + Service + Route).
6. **Rollout wait**: `oc rollout status deployment/coolstore`, with pod/log
   diagnostics and rollback hint on failure.
7. **Verification**: `scripts/verify-deployment.sh` (below).

**Secret handling** (rotation runbook: `docs/migration-notes.md`): if Secret
`coolstore-secrets` is missing, `deploy.sh` generates credentials
(`openssl rand -base64 24`) and creates it; existing secrets are **never
overwritten**. `DB_USERNAME` is fixed to `coolstore` and `AMQP_USERNAME` to
`artemis` to match `support-services.yml` / ConfigMap wiring. The
`CHANGEME` Secret template moved out of `deployment.yml` exactly as the
containerization report recommended, so `oc apply`/kustomize can never reset
credentials.

## Health Verification (skill step 9) — `scripts/verify-deployment.sh`

| Check | Method | Pass criteria |
|---|---|---|
| 9.1 Pods | `oc get pods` phase + Ready condition (app + deps) | Running / Ready=True |
| 9.2 Service | `oc exec` app pod → `curl http://coolstore:80/q/health` (app image ships curl) | HTTP 200 |
| 9.3 Route | external `curl https://<route>/q/health` | HTTP 200 |
| 9.4 Endpoints | REST paths from rgctl graph (see inventory below); public expect 200, `/services/*` expect 200/401/403 | no 404/5xx |
| 9.5 Dependency connectivity | from app pod: `telnet://` TCP probe (postgres:5432, amq-broker:5672), HTTP (keycloak realm) | connected / 200 |

**Endpoint inventory** (rgctl graph: `*Endpoint` classes + `@ApplicationPath("/services")`):

| Method | Path | Auth | Note |
|---|---|---|---|
| GET | `/services/products` | OIDC | list |
| GET | `/services/products/{itemId}` | OIDC | |
| GET | `/services/cart/{cartId}` | OIDC | |
| POST | `/services/cart/checkout/{cartId}` | OIDC | publishes to `orders` topic |
| POST | `/services/cart/{cartId}/{itemId}/{quantity}` | OIDC | add |
| POST | `/services/cart/{cartId}/{tmpId}` | OIDC | set quantity |
| DELETE | `/services/cart/{cartId}/{itemId}/{quantity}` | OIDC | delete |
| GET | `/services/orders` | OIDC | list |
| GET | `/services/orders/{orderId}` | OIDC | |
| GET | `/q/health`, `/q/health/live`, `/q/health/ready` | public | probes |
| GET | `/index.html`, `/app/*`, `/partials/*`, `/bower_components/*`, `/coolstore.json`, `/keycloak.json` | public | AngularJS UI |

Without a bearer token, `/services/*` must return 401 — that simultaneously
proves the endpoints exist and OIDC protection is active (frontend then
redirects to login, matching pre-migration EAP behavior).

## Offline Validation Performed (this environment)

- `bash -n` syntax check on both scripts (bash 5.2); shellcheck unavailable.
- Both scripts' fail-fast paths exercised: missing `oc` produces a clear error
  and non-zero exit (per skill "fail fast with clear error messages").
- All `openshift/*.yml` parse as valid YAML (multi-doc) with expected kinds.
- rgctl graph → `*Endpoint` class files → class-level `@Path` extraction
  (the 9.4 pipeline) yields exactly `/services/products`, `/services/cart`,
  `/services/orders`.
- Manifest consistency: secret refs (`DB_PASSWORD`, `AMQP_PASSWORD`,
  `KC_ADMIN_PASSWORD`) match the generated secret keys; usernames match
  PostgreSQL/AMQ env wiring.

## Rollback (skill)

```bash
oc rollout undo deployment/coolstore -n coolstore-dev        # or --to-revision=N
```
Pre-cutover: keep the EAP deployment running for 30 days and repoint the
Route (see `docs/migration-notes.md` "Performance baseline & cutover").

## Known Issues and Limitations

1. **No live execution**: no `oc`/cluster in the migration environment —
   the scripts are validated offline only (syntax, fail-fast paths, YAML
   validity, endpoint extraction). First real run should be against a dev
   namespace.
2. **Support services are dev-scope** (single-replica PostgreSQL StatefulSet,
   Keycloak `start-dev`, single Artemis broker, `:latest` tags on support
   images) — production guidance in `docs/containerization-report.md`.
3. **Interactive questions mapped to flags**: the skill's AskUserQuestion
   steps (namespace, missing-dependency choice) are exposed as CLI flags
   (`-n`, `--create-namespace`, `--dep-mode`, `--skip-dep`) with safe
   defaults for automation.
4. **Helm/Operator dependency modes** are documented, not automated.

## Next Steps

1. Run `oc login` + `./scripts/deploy.sh` against the dev cluster.
2. Wire `openshift/pipeline.yml` into the repo trigger (CI/CD).
3. Run the E2E checkout journey and `scripts/perf-baseline.sh` against the
   route; record results in `docs/migration-notes.md` before cutover.
4. Production hardening: managed DB, RH-SSO, sealed-secrets/Vault, pinned
   image digests.
