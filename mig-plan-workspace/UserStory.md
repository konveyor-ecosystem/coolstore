# User Stories

CoolStore Monolith migration — JBoss EAP 7.4 / Java EE 7 → Quarkus 3.x / Java 21 on OpenShift.
Tasks referenced below are defined in `tasks.md`.

## User Story 1: Reproducible Quarkus Build Foundation

**As a:** Platform Engineer
**I want:** The CoolStore monolith building as a Quarkus 3 JAR on Java 21 with all dependencies Maven-managed (no system-scoped JARs, no WebLogic shims)
**So that:** Builds are reproducible in containers and CI, and the application runs on a supported cloud-native runtime

---

### Tasks
- ## Task Group 1: Foundation & Build Conversion (tasks.md)

### Acceptance Criteria
- [ ] `mvn clean package` produces a Quarkus runner JAR with `<maven.compiler.release>21</maven.compiler.release>`
- [ ] No `<scope>system</scope>` dependencies or `lib/*.jar` references remain in `pom.xml`
- [ ] `audit-logging-library:2.0.0` resolves from `local-maven-repo/` committed to the repository
- [ ] `src/main/java/weblogic/` package is deleted; no `weblogic.*` imports remain (rgctl graph query returns zero hits)
- [ ] All 30 Java files use `jakarta.*` imports (zero `javax.*` findings on re-analysis)
- [ ] Characterization test suite from Task 1.8 captures pre-migration API contracts

### Details
- **Priority:** High
- **Estimate:** 5 story points

### Preconditions
- Java 21 JDK and Maven available in build environment
- `lib/audit-logging-library-2.0.0.jar` available for vendoring (already in repo)

### Steps to Reproduce / Implementation Notes
1. Convert POM (1.1–1.2), vendor audit JAR (1.3), remove shims (1.4–1.5)
2. Bulk-convert imports (1.6), compile-fix until `mvn package` succeeds (1.7)
3. Capture characterization tests before touching behavior (1.8)

### Dependencies
- None (entry point)

### Test Cases
- Test 1: `mvn clean package` succeeds and runner JAR starts with `java -jar`
- Test 2: `mvn dependency:tree` shows no system scope entries
- Test 3: `grep -r "javax\." src/main/java` returns zero matches
- Test 4: Characterization tests pass against original EAP deployment baseline

### Notes / Comments
- rgctl migration order places `weblogic.application` (step 9) and `weblogic.i18n.logging` (step 39) first among Java packages — removing them unblocks all downstream conversion

---

## User Story 2: Persistent Data Layer on Quarkus

**As a:** Application Developer
**I want:** The 8 JPA entities and Flyway-managed PostgreSQL schema running under Quarkus Hibernate ORM
**So that:** Orders, products, and inventory data survive the migration unchanged with the same schema history

---

### Tasks
- ## Task Group 2: Model & Persistence Migration (tasks.md)

### Acceptance Criteria
- [ ] All entities persist/retrieve identically under `quarkus-hibernate-orm` (@QuarkusTest CRUD tests pass)
- [ ] `quarkus-flyway` executes `V1_1__CreateSchema.sql` and `V1_2__AddInitialData.sql` at startup
- [ ] Datasource configured via `QUARKUS_DATASOURCE_*` (no JNDI `java:jboss/datasources/CoolstoreDS` references)
- [ ] Mutating service methods annotated `@Transactional` (closes 14 static-analysis incidents)
- [ ] Existing `flyway_schema_history` table compatible with quarkus-flyway version

### Details
- **Priority:** High
- **Estimate:** 5 story points

### Preconditions
- User Story 1 complete (Quarkus build works)
- PostgreSQL instance for testing (Quarkus Dev Services acceptable)

### Steps to Reproduce / Implementation Notes
1. Migrate entities to jakarta.persistence (2.1)
2. Replace `persistence/Resources.java` producer with `quarkus-hibernate-orm` config (2.2–2.3)
3. Switch Flyway bootstrap to extension (2.4), externalize datasource (2.6)

### Dependencies
- User Story 1

### Test Cases
- Test 1: @QuarkusTest persists and reads an Order with OrderItems
- Test 2: Startup on empty DB creates schema and seeds initial data
- Test 3: Startup on migrated DB (V1_1, V1_2 already applied) is a no-op
- Test 4: Rollback semantics — exception in @Transactional method leaves no partial writes

### Notes / Comments
- rgctl order: `com.redhat.coolstore.model` (step 17) → `persistence` (step 49); bottom-up conversion keeps compile errors local

---

## User Story 3: Business Services and Asynchronous Order Flow

**As a:** Application Developer
**I want:** The service layer running as ArC CDI beans with the JMS order topic replaced by reactive messaging and audit logging upgraded to library 2.0.0
**So that:** Order processing, inventory notification, promotion, and shipping logic work on Quarkus without EJB, RMI, or filesystem-coupled audit logging

---

### Tasks
- ## Task Group 3: Service Layer Migration (tasks.md)

### Acceptance Criteria
- [ ] All `@Stateless` EJBs are `@ApplicationScoped` with `@Transactional` on mutating methods (closes 5 `ee-to-quarkus-00000` incidents)
- [ ] `OrderServiceMDB` and `InventoryNotificationMDB` consume the order topic via `@Incoming` reactive channels; no `javax.jms`/JNDI/WebLogic client code remains (closes 7 `jms-to-reactive-quarkus-00050` incidents)
- [ ] `ShippingServiceRemote` RMI interface removed; shipping logic reachable as local bean
- [ ] `OrderService` streams audit events via `StreamableAuditLogger` over TCP; `AuditEvent` instantiated as record (no builder)
- [ ] Order placed on topic → persisted + inventory decremented (integration test, incl. low-threshold warning path at quantity < 50)

### Details
- **Priority:** High
- **Estimate:** 8 story points

### Preconditions
- User Story 2 complete (persistence layer on Quarkus)
- AMQ Broker (Artemis) available for integration testing

### Steps to Reproduce / Implementation Notes
1. Convert EJBs to CDI beans (3.1), rewrite both MDB consumers (3.2–3.3)
2. Collapse RMI interface (3.4), upgrade audit logging to 2.0.0 API (3.5)
3. Migrate logger producer and JSON utilities (3.6–3.7), remove `<distributable/>` (3.8)

### Dependencies
- User Stories 1, 2

### Test Cases
- Test 1: Order JSON on `orders` channel → `OrderService.save()` + inventory update called
- Test 2: Inventory below threshold logs supplier warning and does not decrement
- Test 3: Audit event reaches TCP collector with record-formatted AuditEvent
- Test 4: Shipping/promotion calculations match characterization baseline

### Notes / Comments
- `InventoryNotificationMDB.init()` contains dead WebLogic JNDI code (`t3://localhost:7001`) — delete, don't port
- `service` is the largest package (step 93 of 153) — highest migration effort concentration

---

## User Story 4: Secured REST API and UI Serving

**As a:** Frontend/API Consumer
**I want:** The REST endpoints and AngularJS SPA served by Quarkus with OIDC authentication against the existing Keycloak realm
**So that:** Existing clients work unchanged after cutover with modern token-based security

---

### Tasks
- ## Task Group 4: REST & Frontend Migration (tasks.md)

### Acceptance Criteria
- [ ] `/services/products`, `/services/cart`, `/services/orders` behave per characterization contracts (@QuarkusTest)
- [ ] `quarkus-oidc` Bearer auth enforced on `/services/*`; unauthenticated requests get 401, authenticated get 200
- [ ] SPA served from `META-INF/resources`; `web.xml`, `beans.xml`, `keycloak.json` removed from the deployment
- [ ] `/q/health/live` and `/q/health/ready` return 200 with datasource check
- [ ] Keycloak realm `eap` imported from `realm-export.json` works end-to-end (SPA login → token → API call)

### Details
- **Priority:** High
- **Estimate:** 5 story points

### Preconditions
- User Story 3 complete
- Keycloak with realm `eap` running

### Steps to Reproduce / Implementation Notes
1. Migrate JAX-RS application/endpoints (4.1), configure quarkus-oidc (4.2)
2. Relocate webapp assets (4.3–4.4), add health endpoints (4.5)

### Dependencies
- User Story 3

### Test Cases
- Test 1: GET /services/products without token → 401
- Test 2: GET /services/products with valid OIDC token → 200 + product list
- Test 3: SPA loads at `/` and completes catalog → cart → checkout flow
- Test 4: /q/health/ready reports UP only when DB reachable

### Notes / Comments
- rgctl order: `rest` (step 70) before `service` (step 93) — endpoint migration can start in parallel with service conversion once model/persistence are done

---

## User Story 5: Running on OpenShift

**As a:** DevOps Engineer
**I want:** The Quarkus application containerized and deployed to OpenShift with support services, secrets, and a CI/CD pipeline
**So that:** The application runs on the target platform with production-grade deployment, scaling, and security posture

---

### Tasks
- ## Task Group 5: Containerization & OpenShift Deployment (tasks.md)

### Acceptance Criteria
- [ ] Multi-stage Containerfile builds a UBI8/OpenJDK-21 non-root image; passes Trivy scan with no HIGH/CRITICAL findings
- [ ] OpenShift Deployment runs with rolling strategy, resource limits, and health probes on `/q/health/*`
- [ ] PostgreSQL, Keycloak (realm `eap`), and AMQ Broker deployed as support services with correct wiring
- [ ] Secrets template covers DB, OIDC, broker, and audit TCP endpoint credentials; no secrets in image
- [ ] Tekton pipeline builds, scans, and deploys from Git
- [ ] No hardcoded localhost/paths remain (mig-containerization validation clean)

### Details
- **Priority:** High
- **Estimate:** 8 story points

### Preconditions
- User Stories 1–4 complete
- OpenShift project/namespace with quota; internal registry

### Steps to Reproduce / Implementation Notes
1. Containerfile + .dockerignore (5.1), scan and remediate secrets (5.2)
2. Manifests: deployment, support services, secrets/ConfigMaps, pipeline, kustomize (5.3–5.5)
3. Validate with mig-containerization and mig-deploy (5.6–5.7)

### Dependencies
- User Stories 1–4

### Test Cases
- Test 1: `podman build` + image scan clean; image runs standalone with env-only config
- Test 2: Deployment reaches Ready on OpenShift; probes green
- Test 3: Scale to 2 replicas — both serve traffic (stateless verification)
- Test 4: Pipeline promotes a commit to the namespace end-to-end

### Notes / Comments
- The 9 potential secret findings and filesystem audit path (`./device-inventory-audit-logs`) must be resolved before containerization — audit logs now stream over TCP (Story 3)

---

## User Story 6: Cutover with Verified Parity and Rollback Path

**As a:** Product Owner
**I want:** The migration completed with verified functional parity, performance baseline, and a documented rollback path
**So that:** The business can rely on the new platform from day one and we can revert safely if issues emerge

---

### Tasks
- ## Task Group 6: Cutover, Verification & Documentation (tasks.md)

### Acceptance Criteria
- [ ] Full characterization suite passes against the Quarkus app (API, order flow, calculations)
- [ ] Startup time < 5s and memory footprint improved vs. EAP 7.4 WAR baseline (recorded)
- [ ] End-to-end smoke test on OpenShift: browse → cart → checkout → order persisted → inventory decremented → audit event streamed
- [ ] Flyway schema history and seed data verified on OpenShift PostgreSQL
- [ ] Rollback runbook published; EAP 7.4 WAR deployment path retained 30 days post-cutover
- [ ] `docs/migration-notes.md`, README, and team training notes complete

### Details
- **Priority:** High
- **Estimate:** 5 story points

### Preconditions
- User Stories 1–5 complete

### Steps to Reproduce / Implementation Notes
1. Execute suites and capture baselines (6.1–6.2)
2. E2E smoke on OpenShift (6.3–6.4)
3. Publish rollback plan and docs (6.5–6.6)

### Dependencies
- User Stories 1–5

### Test Cases
- Test 1: All characterization tests green on migrated app
- Test 2: Performance baseline report shows targets met
- Test 3: E2E smoke test passes twice consecutively (stability)
- Test 4: Rollback drill: redeploy EAP WAR from git tag against same DB succeeds

### Notes / Comments
- Keep the EAP branch/tag intact; rollback = redeploy WAR + revert DNS/route, database is forward-compatible (schema unchanged)
