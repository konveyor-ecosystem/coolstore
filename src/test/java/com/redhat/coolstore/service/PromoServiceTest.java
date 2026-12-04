package com.redhat.coolstore.service;

import com.redhat.coolstore.model.*;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class PromoServiceTest {

    private ShoppingCartItem item(String itemId, double price, int qty) {
        Product p = new Product(); p.setItemId(itemId); p.setPrice(price);
        ShoppingCartItem sci = new ShoppingCartItem();
        sci.setProduct(p); sci.setPrice(price); sci.setQuantity(qty);
        return sci;
    }

    @Test
    void applies25PercentPromotionToItem329299() {
        ShoppingCart cart = new ShoppingCart();
        cart.addShoppingCartItem(item("329299", 10.0, 2));
        new PromoService().applyCartItemPromotions(cart);
        ShoppingCartItem sci = cart.getShoppingCartItemList().get(0);
        assertEquals(-2.5, sci.getPromoSavings());
        assertEquals(7.5, sci.getPrice());
    }

    @Test
    void noPromotionForOtherItems() {
        ShoppingCart cart = new ShoppingCart();
        cart.addShoppingCartItem(item("165613", 4.15, 1));
        new PromoService().applyCartItemPromotions(cart);
        assertEquals(0.0, cart.getShoppingCartItemList().get(0).getPromoSavings());
    }

    @Test
    void freeShippingWhenCartTotalAtLeast75() {
        ShoppingCart cart = new ShoppingCart();
        cart.setCartItemTotal(75.0); cart.setShippingTotal(8.99);
        new PromoService().applyShippingPromotions(cart);
        assertEquals(-8.99, cart.getShippingPromoSavings());
        assertEquals(0.0, cart.getShippingTotal());
    }

    @Test
    void noFreeShippingBelow75() {
        ShoppingCart cart = new ShoppingCart();
        cart.setCartItemTotal(74.99); cart.setShippingTotal(6.99);
        new PromoService().applyShippingPromotions(cart);
        assertEquals(0.0, cart.getShippingPromoSavings());
        assertEquals(6.99, cart.getShippingTotal());
    }
}
