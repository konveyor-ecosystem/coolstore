package com.redhat.coolstore.service;

import com.redhat.coolstore.model.ShoppingCart;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class ShippingServiceTest {

    private ShoppingCart cart(double total) {
        ShoppingCart sc = new ShoppingCart(); sc.setCartItemTotal(total); return sc;
    }

    @Test
    void shippingTiersMatchCharacterizationBaseline() {
        ShippingService svc = new ShippingService();
        assertEquals(2.99, svc.calculateShipping(cart(0.0)));
        assertEquals(2.99, svc.calculateShipping(cart(24.99)));
        assertEquals(4.99, svc.calculateShipping(cart(25.0)));
        assertEquals(4.99, svc.calculateShipping(cart(49.99)));
        assertEquals(6.99, svc.calculateShipping(cart(50.0)));
        assertEquals(6.99, svc.calculateShipping(cart(74.99)));
        assertEquals(8.99, svc.calculateShipping(cart(75.0)));
        assertEquals(8.99, svc.calculateShipping(cart(99.99)));
        assertEquals(10.99, svc.calculateShipping(cart(100.0)));
        assertEquals(10.99, svc.calculateShipping(cart(9999.99)));
        assertEquals(0.0, svc.calculateShipping(cart(10000.0)));
        assertEquals(0.0, svc.calculateShipping(null));
    }

    @Test
    void insuranceTiersAndRoundingMatchBaseline() {
        ShippingService svc = new ShippingService();
        assertEquals(0.0, svc.calculateShippingInsurance(cart(24.99)));
        assertEquals(0.50, svc.calculateShippingInsurance(cart(25.0)));   // 2%
        assertEquals(1.99, svc.calculateShippingInsurance(cart(99.5)));   // 99.5*0.02=1.99
        assertEquals(1.50, svc.calculateShippingInsurance(cart(100.0)));  // 1.5%
        assertEquals(5.00, svc.calculateShippingInsurance(cart(500.0)));  // 1%
        assertEquals(0.0, svc.calculateShippingInsurance(cart(10000.0)));
    }
}
