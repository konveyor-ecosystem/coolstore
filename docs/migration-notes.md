# CoolStore Monolith — Migration Notes (JBoss EAP 7.4 / Java EE 7 → Quarkus 3.18 / Java 21)

## Build conversion
| Before (Java EE 7) | After (Quarkus 3.18.4) |
|---|---|
| WAR packaging, maven-war-plugin | JAR, quarkus-maven-plugin (fast-jar `target/quarkus-app/`) |
| `javaee-api` provided | `quarkus-arc`, `quarkus-rest`, `quarkus-rest-jackson`, `quarkus-jsonp` |
| `jboss-jms-api` | `quarkus-messaging`, `quarkus-messaging-amqp` |
| Hibernate via persistence.xml | `quarkus-hibernate-orm`, `quarkus-jdbc-postgresql`, `quarkus-flyway` |
| Keycloak EAP adapter | `quarkus-oidc` (Bearer) |
| system-scoped `audit-logging-library:1.0.0` (lib/) | `com.enterprise:audit-logging-library:2.0.0` vendored in `local-maven-repo/` (file:// repository) |
| Java 8 (`source/target 1.8`) | `<maven.compiler.release>21</maven.compiler.release>` |
| `javax.*` imports (100 incidents) | `jakarta.*` (verified: zero `javax.` refs remain) |

## Persistence / transactions
- Deleted `persistence/Resources.java` (`@PersistenceContext @Produces`) — Quarkus injects `EntityManager` via `@Inject`.
- Deleted `persistence.xml` (unit `primary`) — replaced by `application.properties`: `quarkus.datasource.*` (env `QUARKUS_DATASOURCE_*`), `quarkus.hibernate-orm.database.generation=none`.
- JNDI `java:jboss/datasources/CoolstoreDS` → `quarkus.datasource.jdbc.url` (PostgreSQL).
- Deleted `DataBaseMigrationStartup` (manual Flyway 4.1.2 bootstrap) → `quarkus-flyway` (`migrate-at-start=true`), `db/migration/V1_1`/`V1_2` unchanged. Flyway version jump 4.1.2 → quarkus-managed; schema history compatible (SQL is plain DDL/INSERT).
- EJB container-managed TX → Narayana JTA: `@Transactional` on mutating methods (`OrderService.save`, `CatalogService.updateInventoryItems`, `OrderServiceMDB.onMessage`).

## Service layer
- `@Stateless`/`@Stateful` EJBs → ArC `@ApplicationScoped` beans (OrderService, ProductService, CatalogService, PromoService, ShippingService, ShoppingCartService, ShoppingCartOrderProcessor, both MDBs).
- `@Stateful ShoppingCartService` single-cart field → `ConcurrentHashMap<String, ShoppingCart>` keyed by cartId (stateless, horizontally scalable; `<distributable/>` session replication dropped by design).
- JMS `topic/orders` → SmallRye Reactive Messaging over AMQP (AMQ Broker/Artemis): producer emits on `order-events` channel; `OrderServiceMDB` consumes `orders`, `InventoryNotificationMDB` consumes `orders-inventory`; both channels bound to multicast address `orders` so each consumer receives every message (JMS topic semantics). WebLogic JNDI client code (`WLInitialContextFactory`, `t3://localhost:7001`, `PortableRemoteObject.narrow`) deleted.
- RMI: `ShippingServiceRemote` deleted; `ShoppingCartService` injects local `ShippingService` (EAP JNDI lookup `ejb:/ROOT/ShippingService!...` removed).
- Audit logging 2.0.0: `FileSystemAuditLogger` (./device-inventory-audit-logs) → `StreamableAuditLogger` over TCP (`audit.stream.host/port`, env `AUDIT_STREAM_*`); `AuditEvent` built as Java record (no builder); order creation emits `ORDER_CREATED`.
- `Producers` (JUL Logger producer) removed → `org.jboss.logging.Logger` static loggers.
- `weblogic.*` shim package deleted; `StartupListener` → ArC `@Observes Startup/Shutdown`.

## REST / frontend
- `RestApplication @ApplicationPath("/services")` kept; endpoints compile under `jakarta.ws.rs` (`quarkus-rest`).
- `quarkus-oidc` Bearer auth: `/services/*` → `authenticated`, `/q/health/*` and SPA static → `permit`. `web.xml` (incl. `<distributable/>`) and `beans.xml` deleted. `keycloak.json` kept as SPA static asset (browser adapter needs it).
- SPA moved `src/main/webapp/*` → `src/main/resources/META-INF/resources/*`; `index.jsp` → `index.html` (JSP unsupported, session directive dropped); `health.jsp` → `/q/health/live|ready` (quarkus-smallrye-health, incl. DB readiness).
- JAXB `@XmlRootElement` on InventoryEntity dropped (unused for Jackson JSON).

## Tests
- Characterization suite (plain JUnit 5, no infra): `ShippingServiceTest`, `PromoServiceTest` — capture pre-migration fee/insurance/promotion rules; run in `mvn package`.
- `@QuarkusTest` REST/persistence/messaging integration tests require PostgreSQL/Dev Services + Keycloak (no container runtime in the CI sandbox) — deferred to an environment with Docker/Podman.

## Rollback
Pre-migration state tagged `eap-7.4-rollback`. Rollback = check out tag, `mvn clean package` (WAR), redeploy to EAP 7.4, revert route. Schema is unchanged/forward-compatible.
