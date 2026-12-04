# CoolStore Monolith (Quarkus 3.18.4 / Java 21)

CoolStore demo monolith, migrated from JBoss EAP 7.4 / Java EE 7 to **Quarkus 3.18.4 on Java 21**,
packaged as a container for **Red Hat OpenShift** (multi-stage `Containerfile` on UBI8 OpenJDK images).

- REST API under `/services/*` (products, cart, orders) secured by Keycloak OIDC Bearer auth (realm `eap`)
- AngularJS 1.x SPA served from `META-INF/resources` (public)
- PostgreSQL + Flyway schema, AMQ Broker (AMQP multicast `orders`) for the async order flow
- Health: `/q/health/live`, `/q/health/ready`

See [docs/migration-notes.md](docs/migration-notes.md) for the EAP→Quarkus migration details and
[docs/deployment-report.md](docs/deployment-report.md) for the full containerization report.

## Prerequisites

* JDK 21 and Maven 3.9 (local build), or just Podman >= 4.x (container build)
* `oc` CLI logged into an OpenShift 4.x cluster (deployment)

## Build and test locally

```bash
mvn clean package          # runs characterization tests (7) and builds target/quarkus-app/quarkus-run.jar
java -jar target/quarkus-app/quarkus-run.jar   # needs PostgreSQL/Keycloak/AMQ (see below)
```

## Local environment with podman-compose

Starts the app plus PostgreSQL, Keycloak (realm `eap` auto-imported from `realm-export.json`, admin/admin)
and AMQ Broker — mirroring the OpenShift deployment:

```bash
podman-compose up -d
curl -f http://localhost:8080/q/health/ready
```

App: http://localhost:8080 · Keycloak admin: http://localhost:8081

## Build the container image

```bash
podman build -t coolstore-monolith:latest -f Containerfile .
trivy image --severity HIGH,CRITICAL coolstore-monolith:latest   # optional scan
```

## Deploy to OpenShift

One command (prerequisites, namespace, dependencies, image build/push,
ordered manifest apply, rollout, health verification, report):

```bash
scripts/deploy.sh                                  # dev/test: generates random credentials
scripts/deploy.sh --secrets-file /etc/coolstore/secrets.env   # production secrets
scripts/verify-deployment.sh -n coolstore          # re-run health checks any time
scripts/smoke-test.sh -n coolstore                 # E2E: browse -> cart -> checkout -> order
scripts/perf-baseline.sh -n coolstore              # startup/RSS/latency baseline
```

Or step by step:

```bash
oc new-project coolstore

# 1) Secrets — fill in real values first (template has CHANGE_ME placeholders)
oc apply -f openshift/secret-template.yml
oc set data secret/coolstore-secrets \
  --from-literal=QUARKUS_DATASOURCE_PASSWORD='...' \
  --from-literal=AMQP_USERNAME='...' --from-literal=AMQP_PASSWORD='...' \
  --from-literal=KEYCLOAK_ADMIN_PASSWORD='...'

# 2) Build and push the image to the internal registry
podman build -t coolstore-monolith:latest -f Containerfile .
podman tag coolstore-monolith:latest \
  image-registry.openshift-image-registry.svc:5000/coolstore/coolstore-monolith:latest
podman login -u $(oc whoami) -p $(oc whoami -t) image-registry.openshift-image-registry.svc:5000
podman push image-registry.openshift-image-registry.svc:5000/coolstore/coolstore-monolith:latest

# 3) Deploy support services (PostgreSQL StatefulSet, Keycloak, AMQ Broker) and the app
oc apply -k openshift/

# 4) Verify
oc get pods
curl -f https://$(oc get route coolstore-monolith -o jsonpath='{.spec.host}')/q/health/ready
```

Or run everything through CI/CD:

```bash
oc apply -f openshift/pipeline.yml     # Tekton: git-clone -> buildah -> Trivy scan -> deploy
```

**SPA OIDC note**: the SPA's static `keycloak.json` `auth-server-url` must point at the
cluster-reachable Keycloak Route URL (adjust and rebuild, or override the asset).

## Using the app

Navigate to the app Route (or http://localhost:8080 locally). Click **Sign in** and log in with a
Keycloak user created in the `eap` realm (Credentials tab, non-temporary password). Browse products,
add to cart and complete checkout — orders flow to the `orders` AMQP multicast address where both
consumers (order processing, inventory notification) receive them.

## Rollback

Pre-migration state is tagged `eap-7.4-rollback` (retained 30 days post-cutover). Rollback =
redeploy the EAP 7.4 WAR and revert the Route; the database schema is forward-compatible.
See [docs/deployment-report.md](docs/deployment-report.md#rollback-procedure).
