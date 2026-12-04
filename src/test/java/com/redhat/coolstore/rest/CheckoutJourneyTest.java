package com.redhat.coolstore.rest;

import io.quarkus.test.junit.QuarkusTest;
import io.restassured.http.ContentType;
import org.awaitility.Awaitility;
import org.junit.jupiter.api.Order;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.TestMethodOrder;
import org.junit.jupiter.api.MethodOrderer;

import java.time.Duration;

import static io.restassured.RestAssured.given;
import static org.hamcrest.Matchers.*;
import static org.junit.jupiter.api.Assertions.assertEquals;

/** E2E checkout journey (migration tasks 4.5 / 6.1): UI static assets -> catalog -> cart pricing -> checkout -> orders + inventory. */
@QuarkusTest
@TestMethodOrder(MethodOrderer.OrderAnnotation.class)
class CheckoutJourneyTest {

    private static final String CART = "test-cart-1";

    @Test @Order(1)
    void angularWebAppServedAsStaticResources() {
        given().when().get("/index.html").then().statusCode(200).body(containsString("Cool Store"));
        given().when().get("/coolstore.json").then().statusCode(200).body("MONOLITH", equalTo(true));
        given().when().get("/app/app.js").then().statusCode(200);
    }

    @Test @Order(2)
    void healthProbesUp() {
        given().when().get("/q/health/live").then().statusCode(200).body("status", equalTo("UP"));
        given().when().get("/q/health/ready").then().statusCode(200).body("status", equalTo("UP"));
    }

    @Test @Order(3)
    void catalogEndpointPreservesContract() {
        given().when().get("/services/products")
            .then().statusCode(200).contentType(ContentType.JSON)
            .body("size()", equalTo(9))
            .body("[0].itemId", equalTo("165613"))
            .body("find { it.itemId == '329299' }.name", equalTo("Quarkus T-shirt"))
            .body("find { it.itemId == '329299' }.quantity", equalTo(736));
        given().when().get("/services/products/329299")
            .then().statusCode(200).body("price", equalTo(10.0f));
    }

    @Test @Order(4)
    void cartPricingMatchesCharacterizationBaseline() {
        // 2x 329299 @10.00 with 25% promo -> item total 15.00, promo savings -5.00, shipping 2.99 (<25, no insurance)
        given().when().post("/services/cart/{c}/{item}/{q}", CART, "329299", 2)
            .then().statusCode(200)
            .body("cartItemTotal", equalTo(15.0f))
            .body("cartItemPromoSavings", equalTo(-5.0f))
            .body("shippingTotal", equalTo(2.99f))
            .body("cartTotal", equalTo(17.99f));
        // 6x 165614 @14.45 -> item total 101.70 -> shipping 10.99 + insurance 1.53, then free-shipping promo (>=75)
        given().when().post("/services/cart/{c}/{item}/{q}", CART, "165614", 6)
            .then().statusCode(200)
            .body("cartItemTotal", equalTo(101.7f))
            .body("shippingTotal", equalTo(0.0f))
            .body("shippingPromoSavings", equalTo(-12.52f))
            .body("cartTotal", equalTo(101.7f));
        // remove 1x 165614 -> item total 87.25
        given().when().delete("/services/cart/{c}/{item}/{q}", CART, "165614", 1)
            .then().statusCode(200).body("cartItemTotal", equalTo(87.25f));
        // re-add 1x 165614 to restore for checkout
        given().when().post("/services/cart/{c}/{item}/{q}", CART, "165614", 1)
            .then().statusCode(200).body("cartItemTotal", equalTo(101.7f));
    }

    @Test @Order(5)
    void cartIsolationAndTransferByCartId() {
        given().when().get("/services/cart/{c}", "other-cart").then().statusCode(200)
            .body("shoppingCartItemList", empty());
        // transfer items of tmp cart into main cart (POST /{cartId}/{tmpId})
        given().when().post("/services/cart/{c}/{tmp}", "cart-dest", CART).then().statusCode(200)
            .body("shoppingCartItemList.size()", equalTo(2));
    }

    @Test @Order(6)
    void checkoutPersistsOrderAndUpdatesInventory() {
        given().when().post("/services/cart/checkout/{c}", CART)
            .then().statusCode(200)
            .body("shoppingCartItemList", empty())
            .body("cartTotal", equalTo(0.0f));
        // order flows through the messaging channel to OrderServiceMDB and is persisted
        Awaitility.await().atMost(Duration.ofSeconds(15)).untilAsserted(() ->
            given().when().get("/services/orders")
                .then().statusCode(200)
                .body("size()", equalTo(1)));
        given().when().get("/services/orders")
            .then().statusCode(200)
            .body("[0].orderValue", equalTo(101.7f))
            .body("[0].discount", equalTo(-5.0f))
            .body("[0].itemList.size()", equalTo(2));
        // inventory deducted: 329299 736->734, 165614 54->48
        given().when().get("/services/products/329299").then().body("quantity", equalTo(734));
        given().when().get("/services/products/165614").then().body("quantity", equalTo(48));
    }
}
