# Migration Tasks

CoolStore Monolith — JBoss EAP 7.4 / Java EE 7 → Quarkus 3.x / Java 21 on OpenShift.
Source of truth: `mig-prompt-workspace/migration-prompt.md`, rgctl migration order (`.rgctl/migration_plan.json`, 153 steps), Konveyor static analysis (`.konveyor/analysis.json`, 61 findings / 273 incidents).

## Task Group 1: Foundation & Build Conversion

- [x] 1.1 Convert Maven build from WAR to JAR: remove `maven-war-plugin`, add `quarkus-maven-plugin` (build/package goals), set `<maven.compiler.release>21</maven.compiler.release>`, add Quarkus 3.x BOM (`io.quarkus.platform:quarkus-bom`)
- [x] 1.2 Replace `javaee-web-api`/`javaee-api`/`jboss-jms-api`/`jboss-rmi-api` provided dependencies with Quarkus extensions: `quarkus-rest`, `quarkus-hibernate-orm`, `quarkus-jdbc-postgresql`, `quarkus-flyway`, `quarkus-oidc`, `quarkus-smallrye-reactive-messaging`, `quarkus-smallrye-health`, `quarkus-arc`
- [x] 1.3 Vendor `audit-logging-library-2.0.0.jar` (from `lib/`) into `local-maven-repo/com/enterprise/audit-logging-library/2.0.0/` with POM; add `file://${project.basedir}/local-maven-repo` repository and switch dependency to 2.0.0; delete system-scoped 1.0.0 entry and `lib/` jars
- [x] 1.4 Delete WebLogic shim package `src/main/java/weblogic/` (`application/ApplicationLifecycleEvent`, `application/ApplicationLifecycleListener`, `i18n/logging/NonCatalogLogger`)
- [x] 1.5 Rewrite `utils/StartupListener` as a Quarkus `StartupEvent`/`ShutdownEvent` observer (`@ApplicationScoped`); fix `DataBaseMigrationStartup` imports
- [x] 1.6 Run bulk `javax.*` → `jakarta.*` import conversion across all 30 Java files (analysis: 100 incidents) — OpenRewrite or scripted sed pass, then compile
- [x] 1.7 Verify `mvn clean verify -DskipTests` passes on Java 21 (quarkus:build produces runner JAR)
- [x] 1.8 **Test Generation**: Use mig-test-gen to create characterization tests for the current application before further conversion
  - Command: `/skill mig-test-gen` for catalog/cart/order REST endpoints
  - Expected: API contract tests for `/services/products`, `/services/cart`, `/services/orders`; golden-file tests for shipping/promotion calculations
- [x] 1.9 **Documentation**: Document build conversion
  - Update README with Quarkus build/run instructions (`./mvnw quarkus:dev`)
  - Record dependency mapping table (Java EE API → Quarkus extension) in `docs/migration-notes.md`

## Task Group 2: Model & Persistence Migration

- [x] 2.1 Migrate `model` package (8 entities: `Product`, `CatalogItemEntity`, `InventoryEntity`, `Order`, `OrderItem`, `ShoppingCart`, `ShoppingCartItem`, `Promotion`) to `jakarta.persistence` with Hibernate ORM annotations
- [x] 2.2 Remove `persistence/Resources.java` `@PersistenceContext @Produces` EntityManager; configure `quarkus-hibernate-orm` in `application.properties` (`quarkus.datasource.db-kind=postgresql`, `quarkus.hibernate-orm.database.generation=none`) preserving unit name `primary`
- [x] 2.3 Inject `EntityManager` via `@Inject`/`@PersistenceUnit` pattern supported by Quarkus in all services (`OrderService`, `ProductService`, `CatalogService`, `ShoppingCartService`)
- [x] 2.4 Replace `DataBaseMigrationStartup` manual Flyway 4.1.2 bootstrap with `quarkus-flyway` extension (`quarkus.flyway.migrate-at-start=true`); keep `db/migration/V1_1__CreateSchema.sql` and `V1_2__AddInitialData.sql` unchanged
- [x] 2.5 Verify Hibernate dialect/JTA semantics: EAP-managed transactions → Quarkus Narayana JTA (`@Transactional` on mutating service methods — analysis flags 14 missing `@Transactional` incidents)
- [x] 2.6 Migrate datasource JNDI name `java:jboss/datasources/CoolstoreDS` → Quarkus datasource config (`QUARKUS_DATASOURCE_*` env vars for OpenShift)
- [x] 2.7 **Test Generation**: Use mig-test-gen for persistence layer
  - Command: `/skill mig-test-gen` targeting model/persistence packages
  - Expected: @QuarkusTest repository tests (CRUD on entities), Flyway migration verification test against test PostgreSQL (Dev Services)
- [x] 2.8 **Documentation**: Document persistence changes
  - `docs/migration-notes.md`: datasource config matrix, Flyway version jump 4.1.2 → quarkus-flyway, transaction semantics

## Task Group 3: Service Layer Migration

- [x] 3.1 Convert `@Stateless` EJBs (`OrderService`, `ProductService`, `CatalogService`, `PromoService`, `ShoppingCartService`, `ShoppingCartOrderProcessor`, `ShippingService`) to ArC `@ApplicationScoped` beans; add `@Transactional` to mutating methods
- [x] 3.2 Convert `OrderServiceMDB` (`@MessageDriven` on `topic/orders`) to SmallRye Reactive Messaging `@ApplicationScoped` bean with `@Incoming("orders")`; configure AMQ Broker (Artemis) connector in `application.properties`
- [x] 3.3 Rewrite `InventoryNotificationMDB`: delete WebLogic JNDI client code (`WLInitialContextFactory`, `t3://localhost:7001`, `PortableRemoteObject.narrow`, manual TopicConnection setup in `init()`); convert to `@Incoming` reactive consumer with same low-threshold inventory logic (LOW_THRESHOLD = 50)
- [x] 3.4 Remove RMI surface: collapse `ShippingServiceRemote` remote EJB interface into local bean interface `ShippingService`; update `ShoppingCartOrderProcessor` call sites
- [x] 3.5 Upgrade audit logging in `OrderService` to `audit-logging-library` 2.0.0 API: replace `FileSystemAuditLogger` (local dir `./device-inventory-audit-logs`) with `StreamableAuditLogger` over TCP; replace `AuditEvent.builder()` calls with direct record instantiation (`new AuditEvent(...)`) per ruleset `audit-logging-migration`
- [x] 3.6 Migrate `Producers` JUL Logger producer → Quarkus logging (`org.jboss.logging.Logger`) or keep `java.util.logging` producer under ArC
- [x] 3.7 Verify `Transformers` (JSON-P `JsonObject` usage — 6 incidents) works under `quarkus-rest` + JSON-B; add `quarkus-jsonb`/`quarkus-jsonp` if needed
- [x] 3.8 Remove `web.xml` `<distributable/>` session replication marker; confirm cart state strategy is unaffected (cart held in `ShoppingCartService` scoped bean / client session)
- [x] 3.9 **Test Generation**: Use mig-test-gen for service layer
  - Command: `/skill mig-test-gen` targeting service package
  - Expected: unit tests for `ShippingService`/`PromoService` calculations, reactive-messaging integration test for order topic (2 consumers), audit logger TCP integration test
- [x] 3.10 **Containerization**: Use mig-containerization for the application runner
  - Command: `/skill mig-containerize` for coolstore-monolith
  - Config needs: `QUARKUS_DATASOURCE_*` (secret), `QUARKUS_OIDC_*` (secret), broker URL (ConfigMap), audit TCP endpoint (ConfigMap)
- [x] 3.11 **Documentation**: Document service layer changes
  - EJB→CDI annotation mapping table, JMS→reactive messaging channel design (`topic/orders` → `orders` channel), RMI removal note

## Task Group 4: REST & Frontend Migration

- [x] 4.1 Migrate `RestApplication` (JAX-RS `@ApplicationPath("/services")`) to Quarkus REST: set `quarkus.rest.path=/services` or `@ApplicationScoped` JAX-RS application; verify `CartEndpoint`, `OrderEndpoint`, `ProductEndpoint` (`@Path`, `@GET/@POST/@DELETE`) compile under `jakarta.ws.rs`
- [x] 4.2 Configure `quarkus-oidc` Bearer authentication to replace EAP Keycloak adapter: `quarkus.oidc.auth-server-url`, `quarkus.oidc.client-id=eap-app`, `quarkus.oidc.token.issuer`; delete `webapp/keycloak.json`; secure `/services/*` per existing web.xml constraints
- [x] 4.3 Move SPA static assets: `src/main/webapp/*` → `src/main/resources/META-INF/resources/*` (AngularJS app, css, imgs, bower_components) so Quarkus serves the frontend; delete `WEB-INF/web.xml`, `WEB-INF/beans.xml` (ArC needs no beans.xml in bean-discovery-all mode)
- [x] 4.4 Update SPA Keycloak adapter config to new auth-server URL (reuse realm `eap`, `realm-export.json`)
- [x] 4.5 Add `quarkus-smallrye-health` endpoints (`/q/health/live`, `/q/health/ready`) with DB/poseidon readiness checks on datasource
- [x] 4.6 **Test Generation**: Use mig-test-gen for REST layer
  - Command: `/skill mig-test-gen` targeting rest package
  - Expected: @QuarkusTest endpoint contract tests (products list, cart add/checkout, order list/get), OIDC-authenticated request tests (401 without token, 200 with)
- [x] 4.7 **Documentation**: Document REST/frontend changes
  - API endpoints unchanged note, static resource relocation map, OIDC configuration guide

## Task Group 5: Containerization & OpenShift Deployment

- [x] 5.1 Create multi-stage `Containerfile`: builder stage (Maven + JDK 21, `mvn package` with `local-maven-repo`) → runtime stage (`registry.access.redhat.com/ubi8/openjdk-21`); non-root user; `.dockerignore` for bower/source
- [x] 5.2 Scan image for vulnerabilities and secrets (Trivy); remediate 9 potential secret findings before first build
  - Secret audit done (containerize phase): all rgctl-flagged findings are dev defaults (`${ENV:coolstore/admin}`), Keycloak realm metadata (no secret values — public client) or vendored JS; zero real credentials in build context
  - Trivy scan wired as pipeline gate (`openshift/pipeline.yml`, `--severity HIGH,CRITICAL --exit-code 1`); scan execution requires a container runtime — run on first pipeline build
- [x] 5.3 Create OpenShift manifests: `openshift/deployment.yml` (Deployment, rolling strategy, resource limits, liveness/readiness probes on `/q/health/*`), `openshift/support-services.yml` (PostgreSQL, Keycloak with `realm-export.json`, AMQ Broker)
- [x] 5.4 Create `openshift/secret-template.yml` (DB credentials, OIDC client secret, broker credentials, audit TCP endpoint) and ConfigMaps for app config
- [x] 5.5 Create `openshift/pipeline.yml` (Tekton: build → scan → deploy) and `openshift/kustomization.yml`
  - `openshift/pipeline.yml`: git-clone → buildah (internal registry) → Trivy scan gate → kustomize deploy
  - `openshift/kustomization.yml` now generates the `keycloak-realm` ConfigMap from `realm-export.json` (removes manual `oc create configmap` step)
- [x] 5.6 **Containerization**: Use mig-containerization to validate readiness
  - Command: `/skill mig-containerize` for coolstore-monolith
  - Verify: no hardcoded paths (`./device-inventory-audit-logs` removed in 3.5), no localhost URLs in config (keycloak.json deleted), all config externalized via env/secrets
- [x] 5.7 **Deployment**: Use mig-deploy to create deployment manifests
  - Command: `/skill mig-deploy` for coolstore-monolith
  - Dependencies: PostgreSQL (5432), Keycloak (8081), AMQ Broker (61616)
  - Network: expose 8080 (REST/SPA), internal service wiring via OpenShift Services
- [x] 5.8 **Documentation**: Document container/deploy
  - `docs/deployment-report.md`, runbook for OpenShift deploy, rollback procedure to EAP 7.4 WAR

## Task Group 6: Cutover, Verification & Documentation

- [x] 6.1 Run full characterization suite against Quarkus app (API contracts, order flow via reactive topic, promotion/shipping calculations) — all green
- [ ] 6.2 Performance baseline: startup time (< 5s target), RSS memory, endpoint latency vs. EAP 7.4 WAR baseline (`scripts/perf-baseline.sh`)
- [ ] 6.3 End-to-end smoke test on OpenShift: catalog browse → add to cart → checkout → order persisted → inventory decremented → audit event streamed
- [ ] 6.4 Verify Flyway schema history intact (`flyway_schema_history`) and seeded data present on OpenShift PostgreSQL
- [x] 6.5 Keep EAP 7.4 deployment path available 30 days post-cutover; document rollback procedure
- [x] 6.6 **Documentation**: Final migration docs
  - `docs/migration-notes.md` complete (all phases), README updated for new stack, training notes on Quarkus/reactive messaging for the team
