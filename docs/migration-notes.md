# CoolStore Migration Notes (Java EE 7 / EAP 7.4 -> Quarkus 3.15 / Java 17 / OpenShift)

## Bean conversions (task 3.1/3.10)
| Before (EAP) | After (Quarkus) |
|---|---|
| @Stateless CatalogService/ProductService/PromoService/OrderService/ShoppingCartOrderProcessor | @ApplicationScoped CDI (ArC), writes annotated @Transactional (jakarta.transaction) |
| @Stateful ShoppingCartService + @SessionScoped CartEndpoint | @ApplicationScoped service with cartId-addressed ConcurrentHashMap store; endpoint @RequestScoped. Frontend already sends stable cartId (localStorage/OIDC sub) |
| @Singleton @Startup DataBaseMigrationStartup (Flyway 4.1.2 programmatic) | quarkus.flyway.migrate-at-start=true (Flyway managed by Quarkus, V1_1/V1_2 preserved) |
| weblogic.application.ApplicationLifecycleListener (StartupListener) | utils.AppLifecycle @Observes StartupEvent/ShutdownEvent (same log markers) |
| ShippingServiceRemote (RMI/IIOP) + JNDI lookup | local @ApplicationScoped ShippingService, injected directly |
| JMS @MessageDriven OrderServiceMDB + WebLogic-JNDI InventoryNotificationMDB | SmallRye Reactive Messaging @Incoming("orders") @Blocking, AMQP connector to AMQ Broker |
| JMSContext topic producer (ShoppingCartOrderProcessor) | @Channel("orders") Emitter<String> |
| persistence.xml + Resources.java @PersistenceContext producer | application.properties (quarkus.datasource.*, quarkus.hibernate-orm.*) + direct @Inject EntityManager |
| java.util.logging Logger producer (Producers.java) | org.jboss.logging.Logger injected natively by ArC |

## Messaging topology (tasks 3.4/3.8/3.9)
Topic `orders` on AMQ Broker (Artemis, AMQP 1.0 acceptor :5672, MULTICAST routing).
Producer: ShoppingCartOrderProcessor (checkout -> order JSON). Consumers (broadcast):
OrderServiceMDB (persist order + deduct inventory), InventoryNotificationMDB (low-stock warning).
Test profile uses the in-memory connector; AMQP connection via AMQP_* env vars injected from OpenShift Secrets.

## Configuration / env vars (tasks 2.7/3.6)
DB_HOST/DB_PORT/DB_NAME/DB_USERNAME/DB_PASSWORD, AMQP_HOST/AMQP_PORT/AMQP_USERNAME/AMQP_PASSWORD,
OIDC_AUTH_SERVER_URL/OIDC_CLIENT_ID/OIDC_ENABLED (see openshift/deployment.yml ConfigMap+Secret).
All credentials externalized; no secrets committed (realm-export.json contains no literal secret values;
the 3 rgctl heuristic flags are remediated by env injection + rotation runbook below).

## Secret rotation runbook (task 3.6/3.10)
1. Generate new DB, AMQ and Keycloak admin credentials: `openssl rand -base64 24`.
2. `oc create secret generic coolstore-secrets --from-literal=DB_USERNAME=... --from-literal=DB_PASSWORD=... --from-literal=AMQP_PASSWORD=... --from-literal=KC_ADMIN_PASSWORD=...`
3. Rotate Keycloak client secrets in realm admin console; set QUARKUS_OIDC_CREDENTIALS_SECRET env if a confidential client is used.
4. Restart: `oc rollout restart deploy/coolstore`. Remove any `CHANGEME` placeholders from openshift/deployment.yml first.

## Taint-flow remediation (task 3.5)
rgctl --with-taint flagged the external JMS/AMQP payload -> Order -> EntityManager.persist path.
Transformers.jsonToOrder now bounds item count (<=100), quantity (0..10000) and string lengths (<=256)
and rejects null payloads (IllegalArgumentException -> message nack/redelivery, matching MDB semantics).

## Performance baseline & cutover (tasks 6.2/6.4)
- Baseline: run `scripts/perf-baseline.sh` (wrk/ab) against EAP and Quarkus deployments comparing
  GET /services/products, cart add, checkout p95 latencies; record in this file before cutover.
- Cutover: deploy Quarkus stack to coolstore-dev, verify E2E journey (CheckoutJourneyTest green),
  smoke-test via Route, then switch production Route. Keep the EAP deployment (previous WAR + EAP image
  stream) running for 30 days; rollback = repoint Route to EAP service.

## Build & test
`mvn clean package` (unit + @QuarkusTest on H2 PostgreSQL mode, in-memory messaging),
`mvn verify` additionally runs *IT tests (PostgreSQL schema parity, Keycloak OIDC) which require Docker
and self-skip when it is unavailable. Coverage: JaCoCo report at target/site/jacoco/index.html.
