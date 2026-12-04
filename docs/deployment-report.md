# Containerization Report: CoolStore Monolith

**Phase**: 5 — Containerization & OpenShift Deployment (mig-containerize)
**Branch**: `konveyor/migration-1796399790`
**Date**: 2026-12-04

## Executive Summary

- **Application**: CoolStore monolith (migrated from JBoss EAP 7.4 / Java EE 7 to Quarkus 3.18.4 / Java 21)
- **Language/Framework**: Java 21, Quarkus 3.18.4 (REST, Hibernate ORM, Flyway, OIDC, Reactive Messaging/AMQP, SmallRye Health)
- **Build**: Maven 3.9, fast-jar output (`target/quarkus-app/`), vendored `local-maven-repo/` for `audit-logging-library:2.0.0`
- **Base Images**: `registry.access.redhat.com/ubi8/openjdk-21:1.23` (builder) → `ubi8/openjdk-21-runtime:1.23` (runtime)
- **Deployment Target**: Red Hat OpenShift 4.x (internal image registry)
- **Validation**: `mvn clean package` → **BUILD SUCCESS** (7/7 characterization tests green, Java 21, Red Hat OpenJDK 21.0.13 + Maven 3.9.9 locally). Image build/scan/run requires a container runtime not present in this sandbox — commands wired into `openshift/pipeline.yml` and documented below.

## Graph Analysis Findings (rgctl)

Re-indexed for containerization readiness (`rgctl discover . --with-cfg --with-security --with-taint --with-harmonic`):

- **Nodes/Edges**: 28,992 nodes, 87,917 edges (1,325 files)
- **Communities**: 19,110 (modularity 0.74) — dominated by vendored SPA `bower_components` (AngularJS 1.x, PatternFly, D3, C3, lodash); Java backend is a small cohesive set (model/persistence/rest/service/utils). Single container boundary: **one application container** + support services. No microservices split justified at this scale.
- **Circular dependencies**: 233 (almost entirely within vendored frontend JS — static assets, no runtime impact)
- **Potential secrets**: 12 flagged; **audit**: all findings are (a) `${ENV:default}` development defaults in `application.properties` (`coolstore`/`admin` — overridden by OpenShift Secrets), (b) Keycloak realm metadata (`clientAuthenticatorType: client-secret` strings, no secret values — `eap-app` is a public client), (c) vendored third-party JS/test patterns. **No real credentials exist in the build context** (`src/`, `pom.xml`, `local-maven-repo/`); nothing sensitive enters image layers.
- **Taint flows**: 1 (in vendored JS); backend input handled by JAX-RS/Jackson + JPA parameterization.

### External Dependencies (→ container wiring)

| Dependency | Mechanism | Container wiring |
|---|---|---|
| PostgreSQL | `quarkus-jdbc-postgresql`, Flyway (`migrate-at-start`) | `StatefulSet` + 10Gi PVC + headless Service; credentials from `coolstore-secrets` |
| Keycloak 20.0.5 | `quarkus-oidc` Bearer (realm `eap`, client `eap-app`) | Deployment + Service `keycloak:8081`; realm imported from `realm-export.json` via `keycloak-realm` ConfigMap (kustomize-generated) |
| AMQ Broker (Artemis) | SmallRye Reactive Messaging AMQP 1.0, multicast address `orders` (JMS topic semantics for 2 consumers) | Deployment + Service `amq-broker:5672`; credentials from `coolstore-secrets` |
| Audit collector | `StreamableAuditLogger` TCP | `AUDIT_STREAM_HOST/PORT` env (`audit-collector:9999` in cluster; no local collector — app tolerates failed connects) |

### Platform-Specific Code — Resolved Blockers (from migration)

- ❌ `FileSystemAuditLogger` → ✅ TCP `StreamableAuditLogger` (no local disk writes)
- ❌ WebLogic shims / JNDI `t3://localhost:7001` / RMI → ✅ removed (local beans, no vendor lock-in)
- ❌ system-scoped JAR `lib/` → ✅ vendored `local-maven-repo/` (reproducible builds)
- ❌ JNDI datasource → ✅ `quarkus.datasource.*` env-externalized
- All configuration externalized via environment variables (ConfigMap + Secret); **zero hardcoded paths/localhost URLs in app config**

## Containerization Strategy

### Base Image Selection

- **Builder**: `registry.access.redhat.com/ubi8/openjdk-21:1.23` — JDK 21 + Maven 3.9, Red Hat supported, matches `maven.compiler.release=21`
- **Runtime**: `registry.access.redhat.com/ubi8/openjdk-21-runtime:1.23` — JRE-only variant: smaller, no build tools in production image
- **Rationale**: matches migration plan target (`container_base: ubi8/openjdk-21`); tags verified against the Red Hat registry API (`/v2/.../tags/list`) — minor-version pinned (not `latest`) for reproducibility; UBI = freely redistributable, patch-backed
- **Alternative considered**: `ubi9/openjdk-21` (newer base); ubi8 retained to match the plan and the vendored library's certified runtime

### Build Strategy

- **Multi-stage**: (1) builder — `COPY pom.xml + local-maven-repo` (cached dependency layer), then `src`, then `mvn clean package` **with tests** (plain JUnit characterization suite runs in seconds, no infra); (2) runtime — only `target/quarkus-app/` copied (`--chown=185:0`)
- Fixes applied to prior Containerfile: removed malformed `COPY pom.xml local-maven-repo ./local-maven-repo/../` lines; replaced non-UBI `maven:3.9-eclipse-temurin-21` builder with UBI8; added `HEALTHCHECK`; pinned tags

### Security Hardening Applied

- ✅ Multi-stage build (no Maven/JDK/toolchain in runtime image)
- ✅ Non-root execution: `USER 185` in image; `runAsNonRoot`, `runAsUser: 185` in Deployment
- ✅ `readOnlyRootFilesystem: true` + `emptyDir` for `/tmp`
- ✅ All capabilities dropped; `allowPrivilegeEscalation: false`; `seccompProfile: RuntimeDefault` (restricted-v2 compatible)
- ✅ No secrets baked into image — all credentials via OpenShift Secret (`coolstore-secrets`), placeholders only in git
- ✅ Minimal build context (`.dockerignore` excludes `.git`, `.rgctl`, docs, workspaces, `realm-export.json`, etc.)
- ✅ Health probes (liveness + readiness on `/q/health/*`) with tuned periods/timeouts
- ✅ Resource requests/limits on app and all support services
- ✅ Route with edge TLS termination + HTTP→HTTPS redirect
- ✅ Trivy scan gate (`--severity HIGH,CRITICAL --exit-code 1`) in pipeline

## Generated Artifacts

| Artifact | Purpose |
|---|---|
| `Containerfile` | Multi-stage UBI8 build (builder JDK+Maven → runtime JRE, non-root, HEALTHCHECK) |
| `.dockerignore` | Minimal build context |
| `openshift/deployment.yml` | Deployment (2 replicas, rolling, hardened), Service, edge-TLS Route |
| `openshift/support-services.yml` | PostgreSQL StatefulSet + 10Gi PVC, Keycloak (realm import), AMQ Broker (multicast `orders`) |
| `openshift/secret-template.yml` | Secret + ConfigMap templates (CHANGE_ME placeholders) |
| `openshift/kustomization.yml` | Kustomize set; generates `keycloak-realm` ConfigMap from `realm-export.json` |
| `openshift/pipeline.yml` | Tekton pipeline: git-clone → buildah → Trivy scan gate → kustomize deploy |
| `podman-compose.yml` | Local dev environment (app + db + keycloak + amq-broker) |

## Deployment Instructions

### Local (podman-compose)

```bash
podman-compose up -d                  # app:8080, keycloak:8081 (admin/admin)
curl -f http://localhost:8080/q/health/ready
```

### Local (manual)

```bash
podman build -t coolstore-monolith:latest -f Containerfile .
trivy image --severity HIGH,CRITICAL coolstore-monolith:latest
```

### OpenShift

```bash
oc new-project coolstore

# 1. Secrets (fill real values first — never commit credentials)
oc apply -f openshift/secret-template.yml
oc set data secret/coolstore-secrets \
  --from-literal=QUARKUS_DATASOURCE_PASSWORD='...' \
  --from-literal=AMQP_USERNAME='...' --from-literal=AMQP_PASSWORD='...' \
  --from-literal=KEYCLOAK_ADMIN_PASSWORD='...'

# 2. Build & push image
podman build -t coolstore-monolith:latest -f Containerfile .
podman tag coolstore-monolith:latest image-registry.openshift-image-registry.svc:5000/coolstore/coolstore-monolith:latest
podman login -u $(oc whoami) -p $(oc whoami -t) image-registry.openshift-image-registry.svc:5000
podman push image-registry.openshift-image-registry.svc:5000/coolstore/coolstore-monolith:latest

# 3. Deploy (support services + app; keycloak-realm ConfigMap is generated)
oc apply -k openshift/

# 4. Or run the CI/CD pipeline instead of steps 2–3
oc apply -f openshift/pipeline.yml
```

**SPA OIDC note**: `keycloak.json` (SPA static asset) must point at the externally reachable Keycloak Route URL after deploy — update `auth-server-url` and re-build, or serve it via a ConfigMap override.

### Verify

```bash
oc get pods                                    # all Running/Ready
oc get route coolstore-monolith                # external URL
curl -f https://$(oc get route coolstore-monolith -o jsonpath='{.spec.host}')/q/health/ready
oc logs deployment/coolstore-monolith          # Flyway V1_1/V1_2 applied at startup
```

## Configuration Reference

| Variable | Description | Source | Required |
|---|---|---|---|
| `QUARKUS_DATASOURCE_JDBC_URL` | PostgreSQL JDBC URL | ConfigMap | Yes |
| `QUARKUS_DATASOURCE_USERNAME` / `QUARKUS_DATASOURCE_PASSWORD` | DB credentials | Secret | Yes |
| `KEYCLOAK_URL` | OIDC issuer base (realm `eap`) | ConfigMap | Yes |
| `AMQP_HOST` / `AMQP_PORT` | AMQ Broker endpoint | ConfigMap | Yes |
| `AMQP_USERNAME` / `AMQP_PASSWORD` | Broker credentials | Secret | Yes |
| `AUDIT_STREAM_HOST` / `AUDIT_STREAM_PORT` | Audit TCP collector | ConfigMap | No (app retries) |
| `JAVA_OPTS_APPEND` | JVM flags (0.0.0.0 bind, log manager) | Image | No |

## Health and Monitoring

- **Liveness**: `GET /q/health/live` — initial 10s, period 10s, timeout 3s
- **Readiness**: `GET /q/health/ready` — includes datasource check — initial 5s, period 5s, timeout 3s
- **Image HEALTHCHECK** (local runs): 30s interval, 40s start period

## Resource Requirements

| Workload | CPU req/lim | Memory req/lim | Storage |
|---|---|---|---|
| coolstore-monolith (×2) | 250m / 1 | 512Mi / 1Gi | — |
| postgresql (StatefulSet) | 250m / 1 | 256Mi / 1Gi | 10Gi PVC (RWO) |
| keycloak | 250m / 1 | 512Mi / 1Gi | — |
| amq-broker | 250m / 1 | 512Mi / 1Gi | — |

## Security Considerations

- Secrets: OpenShift `coolstore-secrets` only; rotate regularly; consider External Secrets/Vault for production
- Image: UBI-based, tag-pinned, Trivy gate blocks HIGH/CRITICAL; no secrets in layers
- Network: edge TLS on Route; internal cluster traffic plain HTTP
- Runtime: non-root (185), read-only rootfs, all caps dropped, seccomp RuntimeDefault

## Rollback Procedure

```bash
oc rollout undo deployment/coolstore-monolith            # previous revision
oc rollout undo deployment/coolstore-monolith --to-revision=2
# Full rollback to EAP 7.4 WAR: git tag `eap-7.4-rollback` (retained 30 days) —
# build WAR, redeploy to EAP, revert Route. Schema is forward-compatible.
```

## Known Issues and Limitations

1. **Image build not executed here** — no Podman/Docker/Trivy in the sandbox; build commands verified logically (same `mvn clean package` steps passed locally with Java 21/Maven 3.9.9), scan wired as pipeline gate.
2. **Support-service image tags**: `postgresql-13:latest`, `artemiscloud:latest` are rolling tags — pin before production use.
3. **SPA `keycloak.json`** contains a fixed `auth-server-url`; must match the cluster Keycloak route (see deployment note).
4. **Single-broker AMQ** (replicas 1) — dev/test topology; use AMQ Broker Operator clusters for HA production.

## Next Steps

1. ✅ Containerization artifacts complete (Phase 5)
2. ⏳ Run pipeline on a real cluster (build → scan → deploy → E2E smoke, tasks 6.2–6.4)
3. ⏳ Performance baseline (< 5s startup vs EAP) on cluster
4. ⏳ Pin support-service image tags; consider External Secrets operator

---

# Deployment Report: CoolStore Monolith

**Phase**: 6 — Deployment & Verification (mig-deploy)
**Branch**: `konveyor/migration-1796399790`
**Date**: 2026-12-04

## Executive Summary

- **Artifacts**: `scripts/deploy.sh` (full mig-deploy workflow), `scripts/verify-deployment.sh` (step 9 health verification), `scripts/smoke-test.sh` (task 6.3 E2E), `scripts/perf-baseline.sh` (task 6.2)
- **Topology gap closed**: Keycloak Route added to `openshift/support-services.yml` — the AngularJS SPA performs browser OIDC and needs Keycloak reachable externally (flagged as known issue in the Phase 5 report)
- **Validation**: `bash -n` all scripts; full `--dry-run` of `deploy.sh` (all 10 steps planned correctly); YAML structure of modified manifests verified; no rgctl cluster/podman in this sandbox — scripts are ready to run against a real cluster with `oc` access

## Graph Analysis (rgctl, mig-rgctl deploy profile)

Re-indexed with `rgctl discover . --with-cfg --with-security --with-taint --with-harmonic`:
29,079 nodes / 88,112 edges / 19,174 communities (modularity 0.74). Findings used for verification:

- **REST endpoints** (JAX-RS under `@ApplicationPath("/services")`): `GET/POST /services/products[/{itemId}]`, `GET/POST/DELETE /services/cart/{cartId}[...]`, `GET /services/orders[/{orderId}]` — baked into `verify-deployment.sh` § 9.4 and exercised by `smoke-test.sh`
- **Auth policy** (`application.properties`): `/services/*` requires OIDC Bearer (realm `eap`, public client `eap-app`); `/q/health/*` public — so **401 without a token is a PASS** for reachability, and the smoke test creates a dedicated `eap-smoke` client + `smoke-user` (random password) via the Keycloak admin API to obtain tokens
- **Async order flow**: checkout → AMQP multicast `orders` → `OrderServiceMDB` (persist + `ORDER_CREATED` audit event over TCP) + `InventoryNotificationMDB` (inventory decrement via transactional `CatalogService.updateInventoryItems`)
- **Dependencies**: PostgreSQL (5432), Keycloak (8081), AMQ Broker (5672), optional audit-collector (9999)

## Deploy Workflow (scripts/deploy.sh)

Implements the mig-deploy skill, step by step:

| Step | Implementation |
|---|---|
| 1 Prerequisites | `oc` + login, containerization artifacts, rgctl index (optional) |
| 2 Namespace | create if missing (default `coolstore`) |
| 3 Dependency detection | parsed from `openshift/support-services.yml` (postgresql DB, keycloak IdP, amq-broker MQ) |
| 4 Dependency check | existing vs missing (`oc get deployment/statefulset`) |
| 5 Missing dependencies | apply `support-services.yml`, wait for ready pods (300s each); `--skip-deps` for external/managed services (Helm/Operator alternatives documented) |
| 6 Build + push | podman/docker → internal registry (`oc whoami -t` login); `--skip-build` when Tekton pipeline built the image |
| 7 Ordered apply | Secret → ConfigMaps (incl. rendered `keycloak-realm`) → dependencies → app → Route |
| 8 Rollout | `oc rollout status` (300s) with pod/logs diagnostics on failure |
| 9 Verification | delegates to `verify-deployment.sh` |
| 10 Report | cluster/namespace/image/replicas/route, rollback + next steps |

**Secret handling** (safe-order rationale): manifests are applied individually in dependency order instead of `oc apply -k`, because the kustomization includes `secret-template.yml` whose `CHANGE_ME` placeholders would overwrite real in-cluster Secret values on re-apply. If `coolstore-secrets` does not exist, `deploy.sh` renders it to a `chmod 600` temp file (never committed) with values from `--secrets-file` (KEY=VALUE) or randomly generated credentials (dev/test; printed retrieval command). `QUARKUS_DATASOURCE_USERNAME` stays `coolstore` to match `POSTGRESQL_USER` in the PostgreSQL StatefulSet.

## Verification Artifacts

- **`scripts/verify-deployment.sh`** — 9.1 pod status (app + deps), 9.2 Service endpoints, 9.3 Route + health (200), 9.4 graph-derived API endpoints (401 = OIDC enforced; 200 with `--token`), 9.5 TCP connectivity from an app pod to all dependencies, 9.6 **Flyway** `flyway_schema_history` (V1_1, V1_2) + seeded `PRODUCT`/`INVENTORY` rows (task 6.4). Non-zero exit on any FAIL.
- **`scripts/smoke-test.sh`** — task 6.3 E2E: health gate → token acquisition (Keycloak admin API; dedicated smoke client/user) → catalog browse → add to cart (`cartItemTotal` > 0) → checkout → order persisted (poll `/services/orders`, match `productId`) → inventory decrement (psql before/after) → audit event (if `audit-collector` deployed).
- **`scripts/perf-baseline.sh`** — task 6.2: Quarkus startup (log line, target < 5s, EAP 7.4 reference ~45s), RSS (`oc adm top`), endpoint latency avg/min/p95/max (20 samples). Markdown output.

## Known Issues and Limitations

1. **Not executed against a live cluster** — this sandbox has no `oc`/container runtime; scripts are validated (syntax + full dry-run plan) and ready to run. Cluster run remains task 6.2–6.4 execution.
2. **Inventory decrement is advisory** in `InventoryNotificationMDB` for items below the low-stock threshold — the smoke test reports unchanged quantity as informational, only unexpected values fail.
3. **Smoke user/client** (`eap-smoke`/`smoke-user`) remain in realm `eap` after the run (random password per run) — delete via Keycloak admin if unwanted.
4. **Keycloak Route is HTTP (edge-terminated)** for token endpoints; SPA `keycloak.json` `auth-server-url` still needs the external route URL (Phase 5 known issue).

## Rollback

```bash
oc rollout undo deployment/coolstore-monolith -n coolstore
```

## Updated Next Steps

1. ✅ Deployment artifacts complete (Phase 6 scripts + Keycloak Route)
2. ⏳ Run `scripts/deploy.sh` on a real cluster, then `smoke-test.sh` / `perf-baseline.sh` (tasks 6.2–6.4)
3. ⏳ Pin support-service image tags; consider External Secrets operator
