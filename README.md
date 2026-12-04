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
`oc apply -k openshift/` — app Deployment/Service/Route/ConfigMap/Secret, PostgreSQL, AMQ Broker,
Keycloak (realm `eap`), plus Tekton CI pipeline (build → Trivy scan → registry → deploy).
See `docs/migration-notes.md` for the full migration record, secret rotation runbook and EAP rollback path.

## Removed dependencies (migration record)
- `weblogic.*` shim classes (application lifecycle, NonCatalogLogger) → Quarkus `StartupEvent`/JBoss Logging
- `com.enterprise:audit-logging-library` system-scoped JAR → vendored in `local-maven-repo/`
- `ShippingServiceRemote` RMI interface, JMS spec JARs, `persistence.xml` producer → Quarkus-native equivalents
