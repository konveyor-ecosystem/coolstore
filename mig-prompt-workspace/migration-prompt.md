# Migration Prompt

## Current Application Summary

The CoolStore Monolith is a Java EE 7 e-commerce demo application (WAR packaging) deployed on JBoss EAP 7.4. The codebase graph (rgctl, 28,328 nodes / 86,567 edges across 1,274 indexed files) shows a compact, cohesive Java backend — 30 Java source files, 1,785 lines of code across six packages — plus an AngularJS 1.x single-page frontend served from `src/main/webapp` with vendored bower libraries (PatternFly, D3, DataTables). Business logic covers a product catalog, shopping cart, promotion pricing, shipping calculation, and order processing, exposed through JAX-RS REST endpoints.

The application uses EJB 3.2 (`@Stateless`, `@MessageDriven`, `@Singleton @Startup`), CDI 1.1 injection, JPA 2.1 persistence (Hibernate, JTA datasource `java:jboss/datasources/CoolstoreDS` against PostgreSQL with Flyway 4.1.2 schema migrations), and JMS 2.0 for asynchronous order handling on `topic/orders`. One MDB (`InventoryNotificationMDB`) still contains WebLogic-specific JNDI client code (`t3://localhost:7001`, `WLInitialContextFactory`), and `StartupListener` depends on WebLife compat shim classes (`weblogic.application.*`, `weblogic.i18n.logging.NonCatalogLogger`) checked into `src/main/java/weblogic`. A system-scoped custom JAR (`com.enterprise:audit-logging-library:1.0.0` via `lib/`) is used by `OrderService` through a `FileSystemAuditLogger` writing to a local directory. Authentication uses Keycloak 20.0.5 (OIDC public client `eap-app`, realm `eap`).

**Technology Stack:**
- Java 8 (Maven compiler source/target 1.8), Maven WAR build (`com.redhat.coolstore:monolith:1.0.0-SNAPSHOT`)
- Java EE 7: EJB 3.2, CDI 1.1, JPA 2.1 (Hibernate provider), JAX-RS 2.0, JMS 2.0, Common Annotations
- PostgreSQL database; Flyway 4.1.2 migrations (`V1_1__CreateSchema.sql`, `V1_2__AddInitialData.sql`)
- Keycloak 20.0.5 (OIDC, realm `eap`, public client `eap-app`, `realm-export.json` provided)
- Custom `com.enterprise:audit-logging-library:1.0.0` (system-scoped JAR from `lib/`)
- AngularJS 1.x SPA + bower_components (PatternFly/Bootstrap/D3/DataTables)
- Static analysis: 61 findings / 273 incidents — `javax`→`jakarta` imports (100 incidents), missing `@Transactional` (14), `@Stateless` removal (5), JMS-to-reactive (7), session replication `<distributable/>` in web.xml

**Architecture:**
- Monolithic 3-tier architecture (WAR on JBoss EAP 7.4)
- Packages: `model` (8 JPA entities), `persistence` (EntityManager producer), `rest` (3 endpoints + `RestApplication`), `service` (10 classes: catalog, cart, orders, promotions, shipping incl. RMI remote interface `ShippingServiceRemote`, 2 MDBs), `utils` (Flyway startup singleton, logger producer, WebLogic lifecycle listener, JSON transformers), `weblogic` (vendor compat shims)
- Integration points: JMS topic `topic/orders` (2 consumers), PostgreSQL datasource, Keycloak OIDC, remote EJB/RMI (`ShippingServiceRemote`), filesystem audit logging
- Graph: 18,514 communities, modularity 0.746, 232 circular dependencies (mostly in vendored frontend JS), 9 potential secret findings, 1 taint flow (JS build tooling only, no Java taint)

**Scale:**
- 1,785 lines of Java across 30 files; 15,244 functions and 2,824 classes indexed repo-wide (incl. vendored frontend)
- Single deployable (WAR), single Maven module
- Small team demo application — migration risk is concentrated in infrastructure integration (JMS, Keycloak, system-scoped JAR), not code volume

## Target Platform and Technologies

**Target Stack:**
- Quarkus 3.x (Java 21) — recommended target per Konveyor analysis rules (source `openjdk8` → target `quarkus3`) and custom ruleset `audit-logging-migration` which requires Java 21+ for `audit-logging-library` 2.0.0
- Quarkus REST (RESTEasy Reactive) replacing JAX-RS
- ArC CDI (`@ApplicationScoped`, `StartupEvent`) replacing EJB `@Stateless`/`@Singleton @Startup`
- Hibernate ORM with `quarkus-jdbc-postgresql` and `quarkus-flyway` replacing EAP-managed JTA persistence
- SmallRye Reactive Messaging (AMQP/Artemis broker) replacing JMS MDBs and WebLogic JNDI JMS client code
- `quarkus-oidc` (Keycloak Bearer authentication, realm `eap`) replacing EAP Keycloak adapter
- `audit-logging-library` 2.0.0: replace `AuditEvent.builder()` with record instantiation; replace `FileSystemAuditLogger` with `StreamableAuditLogger` over TCP
- Migration rationale: cloud-native runtime with fast startup, container-first builds, and a supported path from Java EE 7 components; aligns with the repo's Konveyor rules targeting Quarkus 3

**Deployment Platform:**
- Red Hat OpenShift 4.x (Kubernetes-based container platform)
- CI/CD: OpenShift Pipelines (Tekton)

**Infrastructure Requirements:**
- Container runtime: Podman (also used for local PostgreSQL/Keycloak dev)
- Orchestration: Kubernetes on OpenShift
- Database: PostgreSQL (retain existing Flyway migrations)
- Messaging: AMQ Broker (Artemis) for order topic
- Identity: Keycloak (reuse realm `eap` from `realm-export.json`)
- Container base: Red Hat Universal Base Image with OpenJDK 21 (`registry.access.redhat.com/ubi8/openjdk-21`)

## Migration Approach

**Strategy:** Phased in-place modernization (bottom-up package migration following rgctl migration order)

**Reasoning:** The Java codebase is small (1,785 LOC, 30 files) and cohesive (modularity 0.746, clean package communities), so strangler-fig decomposition into microservices is unnecessary. The rgctl migration plan (hybrid_default preset, scheduled order, 153 steps) sequences Java packages as: `weblogic.application` (step 9) → `com.redhat.coolstore.model` (17) → `weblogic.i18n.logging` (39) → `com.redhat.coolstore.persistence` (49) → `com.redhat.coolstore.rest` (70) → `com.redhat.coolstore.service` (93) → `com.redhat.coolstore.utils` (95). The primary risks are infrastructure integration (JMS → reactive messaging, Keycloak adapter → quarkus-oidc, system-scoped audit JAR) and the Java 8 → 21 language jump, not code volume. A phased approach converts the build first, then migrates packages bottom-up, keeping the application demonstrable at each phase.

**Phases:**
1. Foundation & Build Conversion — Quarkus BOM/extensions, WAR→JAR, Java 21, vendor audit-logging-library 2.0.0 into a local Maven repository, remove WebLogic shims and system scope
2. Model & Persistence Migration — entities, EntityManager producer, persistence.xml → application.properties, Flyway startup
3. Service Layer Migration — EJB→CDI beans, JMS MDBs→reactive messaging, RMI removal, audit logger upgrade to 2.0.0 API
4. REST & Frontend Migration — JAX-RS→Quarkus REST, quarkus-oidc, static resources to META-INF/resources
5. Containerization & OpenShift Deployment — Containerfile, multi-stage build, manifests, Tekton pipeline
6. Cutover, Verification & Documentation — characterization tests, smoke tests, docs, rollback plan

**Key Considerations:**
- `javax.*` → `jakarta.*` imports across all 30 Java files (100 incidents found by static analysis)
- EJB `@Stateless`/`@Singleton` → ArC `@ApplicationScoped` with `@Transactional` on mutating methods
- JMS `@MessageDriven` on `topic/orders` → SmallRye Reactive Messaging `@Incoming` channel; delete WebLogic JNDI client code in `InventoryNotificationMDB.init()`
- `ShippingServiceRemote` remote EJB interface has no Quarkus equivalent — collapse to a local bean interface
- `@PersistenceContext` EntityManager producer → Hibernate ORM with `quarkus-hibernate-orm` panache-style injection or `EntityManager` CDI producer
- Flyway 4.1.2 (manual `Flyway` API in `DataBaseMigrationStartup`) → `quarkus-flyway` extension managing `db/migration` at startup
- `StartupListener` (WebLogic lifecycle) → Quarkus `StartupEvent`/`ShutdownEvent` observers; delete `weblogic` shim package
- Keycloak adapter config (`keycloak.json`, `web.xml` security constraints) → `quarkus-oidc` Bearer auth properties
- `web.xml` `<distributable/>` session replication has no direct equivalent — rely on stateless design (cart held client-side/service-scoped)
- System-scoped JAR breaks reproducible builds — install `audit-logging-library-2.0.0.jar` (present in `lib/`) into a project-local Maven repository and remove `<scope>system</scope>`
- Data migration: retain PostgreSQL schema and Flyway history; verify `V1_1`/`V1_2` run under quarkus-flyway

## Required Deliverables

### 1. Containerization
- All components must be containerized using Podman-compatible Containerfiles
- Multi-stage builds for optimized image sizes (Maven builder → UBI8 OpenJDK 21 runtime)
- Security scanning of container images (Trivy or equivalent)
- Container registry strategy (OpenShift internal registry)

### 2. OpenShift Deployment
- Kubernetes/OpenShift manifests for the application and support services (PostgreSQL, Keycloak, AMQ Broker)
- Deployment strategies (rolling updates; readiness/liveness probes)
- Resource limits and autoscaling configuration
- Health checks and readiness probes (`quarkus-smallrye-health`)
- ConfigMaps and Secrets management (DB credentials, Keycloak/OIDC, broker, audit TCP endpoint)

### 3. Test Coverage
- **Characterization Tests**: Capture current behavior before migration
  - Critical user journeys: browse catalog, add to cart, apply promotions, checkout, order persistence
  - API contracts: `/services/products`, `/services/cart`, `/services/orders` endpoint behaviors
  - Shipping fee and promotion calculation logic (`ShippingService`, `PromoService`)
  - Order processing pipeline (JMS `topic/orders` consumers)
- **Unit Tests**: Minimum 70% coverage for migrated code
- **Integration Tests**: Database (Flyway + Hibernate), reactive messaging (order topic), OIDC authentication
- **End-to-End Tests**: Complete business workflow through the SPA
- **Performance Tests**: Baseline and target startup/throughput metrics

### 4. Detailed Migration Plan
- Phase-by-phase breakdown with estimates
- Task lists with dependencies (user stories linked to task groups)
- Risk assessment and mitigation strategies
- Rollback procedures (keep EAP 7.4 WAR deployment path for 30 days post-cutover)
- Monitoring and observability setup
- Documentation requirements (migration notes, runbooks)
- Training plan for team on Quarkus/reactive messaging

## Success Criteria

- Application runs as a Quarkus 3.x JAR on Java 21 with all existing REST endpoints functional
- All `javax`→`jakarta`, EJB→CDI, and JMS→reactive-messaging conversions complete; no `weblogic` imports remain
- `audit-logging-library` 2.0.0 in use (record-based `AuditEvent`, `StreamableAuditLogger` over TCP); no system-scoped dependencies in `pom.xml`
- Application containerized and deployed on OpenShift 4.x with health probes, secrets, and support services
- Characterization test suite passes against migrated application (catalog, cart, order flows)
- Startup time and memory footprint improved vs. EAP baseline (target: < 5s startup)
- Flyway-managed PostgreSQL schema unchanged; existing data preserved
- Documentation complete: migration notes, deployment runbook, rollback procedure

## Constraints and Risks

**Constraints:**
- Quarkus 3.x requires Java 17+; audit-logging-library 2.0.0 requires Java 21+ (per custom ruleset `audit-logging-migration`)
- Flyway 4.1.2 is old — quarkus-flyway bundles a newer Flyway; validate migration compatibility
- Bower-based AngularJS frontend is vendored and must keep working from `META-INF/resources` without rebuild
- Keycloak realm must remain compatible with `realm-export.json`

**Risks:**
- JMS topic semantics (durable subscription, auto-acknowledge) may not map 1:1 to reactive messaging channels — mitigation: integration tests on order flow with AMQ Broker
- Remote EJB/RMI removal (`ShippingServiceRemote`) changes the extension surface — mitigation: confirm no external consumers exist (demo app, none expected)
- `InventoryNotificationMDB` contains WebLogic JNDI client code that will fail outside WebLogic — must be rewritten as reactive consumer
- System-scoped audit JAR breaks reproducible container builds — mitigation: local Maven repository with the 2.0.0 jar (available in `lib/`)
- 9 potential secret findings in repo (mostly frontend config) — audit before containerizing
- Session replication (`<distributable/>`) removal changes HA behavior — acceptable for stateless cart design
- Static analysis found 232 circular dependencies (mostly vendored JS) — scope Java-only refactors

---

**Request**: Create a comprehensive migration plan following the above requirements. The plan should include specification, design, task breakdown, and user stories suitable for immediate execution by the development team.
