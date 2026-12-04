package com.redhat.coolstore.it;

import dasniko.testcontainers.keycloak.KeycloakContainer;
import io.quarkus.test.common.QuarkusTestResource;
import io.quarkus.test.common.QuarkusTestResourceLifecycleManager;
import io.quarkus.test.junit.QuarkusTest;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.testcontainers.DockerClientFactory;

import java.util.Map;

import static io.restassured.RestAssured.given;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

/** OIDC enforcement against a real Keycloak 20 realm `eap` (task 4.5). Skips when Docker is unavailable. */
@QuarkusTest
@QuarkusTestResource(KeycloakOidcIT.KeycloakResource.class)
class KeycloakOidcIT {

    @BeforeAll
    static void requireDocker() {
        assumeTrue(dockerAvailable(), "Docker not available - Keycloak OIDC check skipped");
    }

    static boolean dockerAvailable() {
        try { DockerClientFactory.instance().client(); return true; } catch (Throwable t) { return false; }
    }

    public static class KeycloakResource implements QuarkusTestResourceLifecycleManager {
        KeycloakContainer keycloak;

        @Override
        public Map<String, String> start() {
            if (!dockerAvailable()) {
                return Map.of(); // tests self-skip; keep in-JVM test profile
            }
            keycloak = new KeycloakContainer("quay.io/keycloak/keycloak:20.0.5")
                    .withRealmImportFile("realm-export.json");
            keycloak.start();
            return Map.of(
                    "quarkus.oidc.tenant-enabled", "true",
                    "quarkus.oidc.auth-server-url", keycloak.getAuthServerUrl() + "/realms/eap",
                    "quarkus.http.auth.permission.services.policy", "authenticated");
        }

        @Override
        public void stop() {
            if (keycloak != null) keycloak.stop();
        }
    }

    @Test
    void unauthenticatedRequestsAreRejected() {
        given().when().get("/services/products").then().statusCode(401);
    }
}
