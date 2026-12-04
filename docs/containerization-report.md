# Containerization Report: CoolStore Monolith

## Executive Summary

- **Application**: CoolStore monolith — AngularJS web UI + REST services (`/services/*`) + JPA persistence + AMQP order topic, migrated from Java EE 7 / JBoss EAP 7.4 to Quarkus 3.15.1 / Java 17
- **Language/Framework**: Java 17, Quarkus 3.15.1 (Arc, REST/Jackson, Hibernate ORM, Flyway, OIDC, SmallRye Reactive Messaging AMQP, SmallRye Health), Maven build
- **Base Image**: `registry.access.redhat.com/ubi9/openjdk-17:1.18` (builder, ships Maven) → `ubi9/openjdk-17-runtime:1.18` (runtime, JRE only)
- **Deployment Target**: OpenShift (`coolstore-dev` namespace, Kustomize + Tekton pipeline)
- **Migration Complexity**: Low–Medium — single deployable monolith; all platform dependencies already externalized to env vars by the migration
- **Build Validation**: `mvn -B -DskipTests clean package` (the exact builder-stage command) passes; image build runs in CI via buildah + Trivy scan (no container runtime in the migration environment)

## Graph Analysis Findings (rgctl)

Index: `rgctl discover . --with-cfg --with-security --with-taint --with-harmonic`

### Application Structure
- **Files indexed**: 1330 (3 parse failures)
- **Nodes / Edges**: 29,212 / 88,452
- **Functions**: 15,261 (avg complexity 2.4; 258 high, 848 medium)
- **Communities**: 19,303 (modularity 0.74) — dominated by vendored `bower_components` (angular, d3, c3, isotope); **no service boundaries suitable for decomposition → one application container**
- **Circular dependencies**: 235 (all within vendored frontend libs or JPA model graphs; no containerization impact)
- **PageRank hotspots**: all in vendored frontend JS (`isotope.js parseFloat`, `d3.js call`, …) → served as static resources by Quarkus, included in the image, not runtime risk

### External Dependencies (from graph + `application.properties`)
| Dependency | Evidence | Container strategy |
|---|---|---|
| PostgreSQL 15 | `quarkus-jdbc-postgresql`, `quarkus-flyway` (migrate-at-start), `DB_*` env vars | StatefulSet + 10Gi PVC (`openshift/support-services.yml`); external managed DB recommended for production |
| AMQ Broker (Artemis, AMQP 1.0) | `quarkus-messaging-amqp`, `orders` topic, `AMQP_*` env vars | Deployment (`support-services.yml`), topic `orders` MULTICAST routing |
| Keycloak (realm `eap`, client `eap-app`) | `quarkus-oidc`, `OIDC_*` env vars | Deployment with realm import ConfigMap (`support-services.yml`) |

### Platform-Specific Code Identified
- **Hardcoded paths**: none in `src/main/java` (verified via graph + source grep)
- **Hardcoded localhost**: none in main sources — all connection hosts default to env-var overrides (`DB_HOST`, `AMQP_HOST`, `OIDC_AUTH_SERVER_URL`), overridden by ConfigMap `coolstore-config`
- **Secrets**: rgctl `--with-security` raised 1 heuristic flag; remediated by the migration (no literal secrets in repo; `realm-export.json` contains no secret material) — see `docs/migration-notes.md` secret-rotation runbook
- **Taint flows**: 2 flagged; already remediated in `Transformers.jsonToOrder` (payload bounds ≤100 items, quantity 0..10000, strings ≤256)

### Build Blocker Found and Fixed
The migrated source did not compile — the container builder stage (`RUN mvn -B -DskipTests clean package`) failed:

- `ShoppingCartOrderProcessor` imported `io.smallrye.reactive.messaging.Emitter` (does not exist in SmallRye RM 4.24) and called `sendAndAwait` (not on the MP spec `Emitter`).
- **Fix**: `@Inject @Channel("orders") MutinyEmitter<String>` (`io.smallrye.reactive.messaging.MutinyEmitter`) with `sendAndAwait(...)` — preserves the intended await-acknowledgement semantics.

## Containerization Strategy

### Base Image Selection
- **Builder**: `registry.access.redhat.com/ubi9/openjdk-17:1.18` — Red Hat supported, includes OpenJDK 17 + Maven; pinned tag (not `latest`) per hardening checklist
- **Runtime**: `registry.access.redhat.com/ubi9/openjdk-17-runtime:1.18` — JRE-only variant, smaller attack surface; UBI9 chosen over the previous UBI8 per skill guidance for JDK 17

### Build Strategy
- **Type**: Multi-stage (Maven builder → JRE runtime)
- **Artifact**: Quarkus *fast-jar* (`target/quarkus-app/`), copied without sources, tests, `.git`, or the project-local Maven repo
- **Layer caching**: `pom.xml` + vendored `local-maven-repo/` (audit-logging-library) copied before sources; dependency layer cached via `dependency:go-offline`

### Security Hardening Applied
- ✅ Multi-stage build — no build tools/Maven cache in the runtime image
- ✅ Non-root `USER 1001`; `chown 1001:0` + `g+rwX` (OpenShift arbitrary-UID pattern)
- ✅ Runtime image pinned to a specific tag (`1.18`)
- ✅ Secrets externalized (OpenShift Secret `coolstore-secrets`) — no credentials in image layers
- ✅ `HEALTHCHECK` on the public `/q/health` endpoint
- ✅ `.dockerignore` excludes `.rgctl/`, docs, workspaces, tests, deploy assets
- ✅ Pod securityContext: `runAsNonRoot`, `seccompProfile: RuntimeDefault`
- ✅ Container securityContext: `allowPrivilegeEscalation: false`, `capabilities: drop: [ALL]`, `readOnlyRootFilesystem: true`, `runAsUser: 1001`
- ✅ Writable `/tmp` via `emptyDir` only; root filesystem read-only
- ✅ Route with TLS edge termination + HTTP→HTTPS redirect
- ✅ Resource requests/limits on every container (app + support services)
- ✅ Readiness/liveness probes on all workloads (`/q/health/ready`, `/q/health/live` — OIDC-exempt public paths)

## Generated Artifacts

| File | Purpose |
|---|---|
| `Containerfile` | Hardened multi-stage UBI9 build (buildah/podman compatible) |
| `.dockerignore` | Minimal build context |
| `openshift/deployment.yml` | ConfigMap, Secret template, hardened Deployment, Service, TLS Route |
| `openshift/support-services.yml` | PostgreSQL StatefulSet + 10Gi PVC, AMQ Broker, Keycloak + realm import |
| `openshift/kustomization.yml` | `oc apply -k openshift/` entrypoint |
| `openshift/pipeline.yml` | Tekton: build → Trivy scan → push → deploy |
| `podman-compose.yml` | Local dev stack mirroring OpenShift (app + PostgreSQL + AMQ + Keycloak) |
| `docs/containerization-report.md` | This report |

## Deployment Instructions

```bash
# 0. Prerequisites: oc CLI logged in, container runtime for image build
oc new-project coolstore-dev

# 1. Secrets (NEVER commit real values; deployment.yml carries CHANGEME placeholders —
#    after creating real secrets imperatively, remove the Secret doc from deployment.yml
#    so re-applies cannot overwrite credentials)
oc create secret generic coolstore-secrets \
  --from-literal=DB_USERNAME=coolstore \
  --from-literal=DB_PASSWORD="$(openssl rand -base64 24)" \
  --from-literal=AMQP_PASSWORD="$(openssl rand -base64 24)" \
  --from-literal=KC_ADMIN_PASSWORD="$(openssl rand -base64 24)"

# 2. Keycloak realm (from repo root)
oc create configmap keycloak-realm --from-file=realm-export.json=realm-export.json

# 3. Build and push the image
podman build -t image-registry.openshift-image-registry.svc:5000/coolstore-dev/coolstore:latest -f Containerfile .
podman login -u $(oc whoami) -p $(oc whoami -t) image-registry.openshift-image-registry.svc:5000
podman push image-registry.openshift-image-registry.svc:5000/coolstore-dev/coolstore:latest
#    (or run the Tekton pipeline: openshift/pipeline.yml)

# 4. Deploy everything
oc apply -k openshift/

# 5. Verify
oc get pods && oc get route coolstore
curl -fsS https://$(oc get route coolstore -o jsonpath='{.spec.host}')/q/health
```

Local development: `podman-compose up -d --build` (app on :8080, Keycloak on :8081, AMQ console on :8161).

## Configuration Reference

| Variable | Description | Source | Required |
|---|---|---|---|
| `DB_HOST/PORT/NAME` | PostgreSQL endpoint | ConfigMap | Yes |
| `DB_USERNAME/PASSWORD` | Database credentials | Secret | Yes |
| `AMQP_HOST/PORT/USERNAME/PASSWORD` | AMQ Broker endpoint + credentials | ConfigMap + Secret | Yes |
| `OIDC_AUTH_SERVER_URL` | Keycloak realm URL | ConfigMap | Yes |
| `OIDC_CLIENT_ID` | OIDC client (`eap-app`) | ConfigMap | Yes |
| `OIDC_ENABLED` | Toggle OIDC (tests/dev) | ConfigMap | No |
| `JAVA_OPTS` | JVM opts (overridable; includes `MaxRAMPercentage=75.0`) | ConfigMap | No |

**Resources (app pod)**: requests 250m CPU / 512Mi memory; limits 1 CPU / 1Gi memory. PostgreSQL: 10Gi PVC (RWO).

## Health and Monitoring
- **Readiness**: `GET /q/health/ready` (initial 10s, period 5s)
- **Liveness**: `GET /q/health/live` (initial 20s, period 10s)
- Both are OIDC-exempt public paths (see `application.properties`); Dockerfile `HEALTHCHECK` uses `GET /q/health`

## Rollback Procedure

```bash
oc rollout history deployment/coolstore
oc rollout undo deployment/coolstore            # or --to-revision=N
```
The pre-migration EAP deployment should be retained per `docs/migration-notes.md` cutover plan (Route repoint = rollback).

## Known Issues and Limitations

1. **Image not built locally**: no podman/docker in the migration environment — the builder-stage Maven build was validated directly (`BUILD SUCCESS`); image build + Trivy scan execute in the Tekton pipeline.
2. **Support services are dev-scope**: PostgreSQL StatefulSet (single replica), Keycloak `start-dev` mode, AMQ single broker. For production use a managed database, RH-SSO/Keycloak in production mode, and a broker cluster.
3. **`:latest` tags on support images** (postgresql-15, artemis, keycloak) — pin to digest/version in production.
4. **Secret template placeholders** (`CHANGEME`) in `deployment.yml` — replace with imperative secret creation (see Deployment Instructions step 1).

## Next Steps

1. ✅ Containerization complete (this stage)
2. ⏳ Deploy to `coolstore-dev` and run E2E checkout journey (`CheckoutJourneyTest`)
3. ⏳ CI/CD: wire `openshift/pipeline.yml` into the repo's trigger
4. ⏳ Performance baseline via `scripts/perf-baseline.sh` before cutover
5. ⏳ Production hardening: managed DB, RH-SSO, secret manager (Vault/sealed-secrets)
