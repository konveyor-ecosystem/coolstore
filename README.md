# Red Hat Cool Store — Monolith (Quarkus)

Modernized e-commerce monolith: **Quarkus 3.15 / Java 17** (was Java EE 7 on JBoss EAP 7.4),
JPA/Hibernate ORM + Flyway on **PostgreSQL**, REST endpoints under `/services/*`, Keycloak
**OIDC** bearer auth (realm `eap`), SmallRye Reactive Messaging over **AMQP 1.0** (AMQ Broker/Artemis),
AngularJS 1.x UI served as static resources from `META-INF/resources`.

## Build & run
```bash
mvn clean package                      # unit + @QuarkusTest suite
java -jar target/quarkus-app/quarkus-run.jar   # needs PostgreSQL+AMQ+Keycloak, or:
mvn quarkus:dev -Dquarkus.profile=dev  # local dev
```
Container: `podman build -f Containerfile -t coolstore:latest .` (multi-stage, UBI8/OpenJDK-17,
vendored audit JAR in `local-maven-repo/` — no system-scoped dependencies).

## Configuration (env vars)
`DB_HOST/DB_PORT/DB_NAME/DB_USERNAME/DB_PASSWORD`, `AMQP_HOST/AMQP_PORT/AMQP_USERNAME/AMQP_PASSWORD`,
`OIDC_AUTH_SERVER_URL/OIDC_CLIENT_ID/OIDC_ENABLED` — see `src/main/resources/application.properties`.

## Tests
`mvn verify` — contract/pricing/characterization tests (H2 PostgreSQL mode + in-memory messaging),
plus Docker-guarded integration tests (`PostgresSchemaParityIT`, `KeycloakOidcIT`).
JaCoCo coverage: `target/site/jacoco/index.html`.

## Deploy (OpenShift)
```bash
./scripts/deploy.sh        # prereqs -> secrets -> realm -> deps -> app -> rollout -> verify
./scripts/verify-deployment.sh -n coolstore-dev   # standalone health verification
```
One-command, idempotent deployment (mig-deploy): generates the `coolstore-secrets`
Secret if missing (never overwrites — rotation runbook in `docs/migration-notes.md`),
upserts the Keycloak realm ConfigMap from `realm-export.json`, deploys PostgreSQL /
AMQ Broker / Keycloak from `openshift/support-services.yml`, applies the app
(`openshift/deployment.yml`: ConfigMap + Deployment + Service + TLS Route) and waits
for rollout. Plain-manual path: create the secret + realm ConfigMap first (see
`openshift/secret-template.yml` / `openshift/kustomization.yml`), then `oc apply -k openshift/`.
Tekton CI pipeline (build → Trivy scan → registry → deploy) in `openshift/pipeline.yml`.
Full details, endpoint inventory and rollback: `docs/deployment-report.md`; migration
record and EAP rollback path: `docs/migration-notes.md`.

## Removed dependencies (migration record)
- `weblogic.*` shim classes (application lifecycle, NonCatalogLogger) → Quarkus `StartupEvent`/JBoss Logging
- `com.enterprise:audit-logging-library` system-scoped JAR → vendored in `local-maven-repo/`
- `ShippingServiceRemote` RMI interface, JMS spec JARs, `persistence.xml` producer → Quarkus-native equivalents
