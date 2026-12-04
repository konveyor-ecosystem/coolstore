# User Stories

Groups task groups from `mig-plan-workspace/tasks.md` into deliverable stories for the CoolStore Monolith → Quarkus/OpenShift migration.

## User Story 1: Reproducible Quarkus Build Foundation

**As a:** Platform Engineer
**I want:** The CoolStore monolith building as a Quarkus 3.x JAR with Java 17, free of the WebLogic shim and the system-scoped audit JAR
**So that:** The application can be built, scanned, and run in containers on OpenShift without vendor or local-file dependencies

---

### Tasks
- ## Task Group 1: Foundation & Build Conversion (tasks.md)

### Acceptance Criteria
- [ ] `mvn package` produces a runnable Quarkus JAR with Java 17; WAR packaging removed
- [ ] No `weblogic.*` shim classes and no `<scope>system</scope>` dependencies remain in `pom.xml`
- [ ] `rgctl rules` reports zero blocking `javax.*` framework violations in app code
- [ ] Containerfile builds the image successfully from a clean checkout

### Details
- **Priority:** High
- **Estimate:** 5 story points

### Preconditions
- Audit-logging-library available in a private Maven repository
- Quarkus extension versions agreed (BOM 3.x)

### Dependencies
- None (first story)

### Test Cases
- Test 1: Clean-container `mvn verify` passes - expected: build green without local `lib/` references
- Test 2: `@QuarkusTest` smoke test starts application context

---

## User Story 2: Persistent Data Layer on Quarkus

**As a:** Application Developer
**I want:** The domain model and persistence layer (`model`, `persistence` packages) running on Hibernate ORM with Flyway-managed PostgreSQL
**So that:** Existing data and schema history are preserved when the application moves off JBoss EAP

---

### Tasks
- ## Task Group 2: Model & Persistence Migration (tasks.md)

### Acceptance Criteria
- [ ] All 8 model classes compile with `jakarta.persistence`; 4 entities persist correctly
- [ ] Flyway runs `V1_1`/`V1_2` at startup against PostgreSQL with identical schema
- [ ] JPA CRUD tests pass against a PostgreSQL Testcontainer

### Details
- **Priority:** High
- **Estimate:** 5 story points

### Preconditions
- User Story 1 complete (Quarkus build available)

### Dependencies
- User Story 1

### Test Cases
- Test 1: Schema parity check — Flyway-migrated schema matches EAP-produced schema
- Test 2: CRUD round-trip test for `CatalogItemEntity`, `InventoryEntity`, `Order`, `Product`

---

## User Story 3: Business Services and Asynchronous Order Flow

**As a:** Application Developer
**I want:** The service layer converted from EJBs to Quarkus CDI beans with JMS MDBs replaced by reactive messaging against AMQ Broker
**So that:** Catalog, cart, promotion, shipping, and order processing work identically on the new runtime without EAP

---

### Tasks
- ## Task Group 3: Service Layer Migration (tasks.md)

### Acceptance Criteria
- [ ] All 5 `@Stateless` services and `@Singleton @Startup` bean run as `@ApplicationScoped` CDI beans with `StartupEvent` hooks
- [ ] `OrderServiceMDB`/`InventoryNotificationMDB` behavior reproduced via `@Incoming`/`@Outgoing` channels on Artemis
- [ ] `ShippingServiceRemote` RMI interface removed with no functional loss
- [ ] Cart behavior characterization tests green after statefulness redesign
- [ ] 3 flagged secrets rotated and externalized; taint-flow finding remediated or documented

### Details
- **Priority:** High
- **Estimate:** 8 story points

### Preconditions
- User Story 2 complete (entities + datasource available)

### Dependencies
- User Story 2

### Test Cases
- Test 1: Order placement produces expected JMS messages on Artemis queue/topic
- Test 2: Pricing/promotion/shipping unit tests match characterization baselines
- Test 3: Security scan re-run shows zero unrotated secrets in repo

---

## User Story 4: Secured REST API and UI Serving

**As a:** API Consumer
**I want:** The same REST contract served by Quarkus with Keycloak OIDC protection and the AngularJS UI as static resources
**So that:** Existing frontend and clients keep working without changes after cutover

---

### Tasks
- ## Task Group 4: REST & Frontend Migration (tasks.md)

### Acceptance Criteria
- [ ] All 3 endpoint classes expose identical paths/verbs/payloads (24 `@Path` mappings)
- [ ] Endpoints enforce OIDC Bearer auth against realm `eap`; unauthenticated calls rejected as before
- [ ] AngularJS app loads and functions from Quarkus static resources
- [ ] Endpoint contract tests and OIDC integration tests pass

### Details
- **Priority:** High
- **Estimate:** 5 story points

### Preconditions
- User Story 3 complete (services available to endpoints)

### Dependencies
- User Story 3

### Test Cases
- Test 1: Contract tests assert 200/payload parity for products/cart/orders endpoints
- Test 2: OIDC flow — realm user obtains token and accesses protected endpoint

---

## User Story 5: Running on OpenShift

**As a:** DevOps Engineer
**I want:** The Quarkus application and its dependencies (PostgreSQL, AMQ, Keycloak) deployed on OpenShift with CI/CD
**So that:** The modernized application is production-hosted with health checks, secrets management, and automated delivery

---

### Tasks
- ## Task Group 5: Containerization & OpenShift Deployment (tasks.md)

### Acceptance Criteria
- [ ] Tekton pipeline builds, scans, and deploys the image to the dev namespace
- [ ] Liveness/readiness probes green; rolling updates preserve availability
- [ ] All credentials sourced from OpenShift Secrets/ConfigMaps (none in image or repo)

### Details
- **Priority:** Medium
- **Estimate:** 8 story points

### Preconditions
- User Stories 1–4 complete

### Dependencies
- User Story 4

### Test Cases
- Test 1: Pipeline run produces scanned, deployable image
- Test 2: Route serves UI; health endpoints return UP

---

## User Story 6: Validated Cutover

**As a:** Product Owner
**I want:** A fully verified migration with E2E, performance, and coverage evidence before production cutover
**So that:** The business accepts the new platform with confidence and a documented rollback path

---

### Tasks
- ## Task Group 6: Cutover, Verification & Documentation (tasks.md)

### Acceptance Criteria
- [ ] E2E checkout journey passes on OpenShift deployment
- [ ] Performance within agreed baseline tolerance
- [ ] ≥80% unit coverage; characterization suite green
- [ ] Cutover executed with 30-day EAP rollback path; runbooks delivered

### Details
- **Priority:** Medium
- **Estimate:** 5 story points

### Preconditions
- User Story 5 complete

### Dependencies
- User Story 5

### Test Cases
- Test 1: E2E checkout journey (browse → cart → order) succeeds
- Test 2: Load test meets baseline response-time targets
