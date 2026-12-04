package com.redhat.coolstore.service;

import com.redhat.coolstore.model.ShoppingCart;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;

/**
 * Characterization tests for shipping fee/insurance calculation logic,
 * captured from the pre-migration behavior (baseline).
 */
class ShippingServiceTest {

    private final ShippingService shippingService = new ShippingService();

    private ShoppingCart cartWithTotal(double total) {
        ShoppingCart sc = new ShoppingCart();
        sc.setCartItemTotal(total);
        return sc;
    }

    @Test
    void shippingTiersMatchBaseline() {
        assertEquals(2.99, shippingService.calculateShipping(cartWithTotal(0)));
        assertEquals(2.99, shippingService.calculateShipping(cartWithTotal(24.99)));
        assertEquals(4.99, shippingService.calculateShipping(cartWithTotal(25)));
        assertEquals(4.99, shippingService.calculateShipping(cartWithTotal(49.99)));
        assertEquals(6.99, shippingService.calculateShipping(cartWithTotal(50)));
        assertEquals(6.99, shippingService.calculateShipping(cartWithTotal(74.99)));
        assertEquals(8.99, shippingService.calculateShipping(cartWithTotal(75)));
        assertEquals(8.99, shippingService.calculateShipping(cartWithTotal(99.99)));
        assertEquals(10.99, shippingService.calculateShipping(cartWithTotal(100)));
        assertEquals(10.99, shippingService.calculateShipping(cartWithTotal(9999.99)));
        assertEquals(0, shippingService.calculateShipping(cartWithTotal(10000)));
        assertEquals(0, shippingService.calculateShipping(null));
    }

    @Test
    void insuranceTiersMatchBaseline() {
        assertEquals(0, shippingService.calculateShippingInsurance(cartWithTotal(10)));
        assertEquals(0.5, shippingService.calculateShippingInsurance(cartWithTotal(25)));   // 2%
        assertEquals(1.99, shippingService.calculateShippingInsurance(cartWithTotal(99.5))); // 2%
        assertEquals(1.5, shippingService.calculateShippingInsurance(cartWithTotal(100)));  // 1.5%
        assertEquals(7.5, shippingService.calculateShippingInsurance(cartWithTotal(499.99))); // 1.5%
        assertEquals(5.0, shippingService.calculateShippingInsurance(cartWithTotal(500.01))); // 1%
        assertEquals(99.99, shippingService.calculateShippingInsurance(cartWithTotal(9999))); // 1%
        assertEquals(0, shippingService.calculateShippingInsurance(cartWithTotal(10000)));
    }
}
