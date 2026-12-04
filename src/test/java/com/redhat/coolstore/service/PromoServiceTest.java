package com.redhat.coolstore.service;

import com.redhat.coolstore.model.Product;
import com.redhat.coolstore.model.Promotion;
import com.redhat.coolstore.model.ShoppingCart;
import com.redhat.coolstore.model.ShoppingCartItem;

import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.assertEquals;

/** Characterization tests for promotion rules (baseline behavior). */
class PromoServiceTest {

    private final PromoService promoService = new PromoService();

    private ShoppingCart cartWithItem(String itemId, double price, int qty) {
        Product p = new Product();
        p.setItemId(itemId);
        p.setPrice(price);
        ShoppingCartItem sci = new ShoppingCartItem();
        sci.setProduct(p);
        sci.setQuantity(qty);
        sci.setPrice(price);
        ShoppingCart sc = new ShoppingCart();
        sc.addShoppingCartItem(sci);
        return sc;
    }

    @Test
    void promoSetContainsSeededPromotion() {
        assertEquals(1, promoService.getPromotions().size());
        Promotion p = promoService.getPromotions().iterator().next();
        assertEquals("329299", p.getItemId());
        assertEquals(0.25, p.getPercentOff());
    }

    @Test
    void applies25PercentOffPromotionToItem329299() {
        ShoppingCart sc = cartWithItem("329299", 10.0, 1);
        promoService.applyCartItemPromotions(sc);
        ShoppingCartItem sci = sc.getShoppingCartItemList().get(0);
        assertEquals(7.5, sci.getPrice());
        assertEquals(-2.5, sci.getPromoSavings());
    }

    @Test
    void noPromotionForOtherItems() {
        ShoppingCart sc = cartWithItem("165613", 10.0, 2);
        promoService.applyCartItemPromotions(sc);
        assertEquals(10.0, sc.getShoppingCartItemList().get(0).getPrice());
        assertEquals(0, sc.getShoppingCartItemList().get(0).getPromoSavings());
    }

    @Test
    void freeShippingWhenCartTotalAtLeast75() {
        ShoppingCart sc = new ShoppingCart();
        sc.setCartItemTotal(75);
        sc.setShippingTotal(8.99);
        promoService.applyShippingPromotions(sc);
        assertEquals(0, sc.getShippingTotal());
        assertEquals(-8.99, sc.getShippingPromoSavings());
    }

    @Test
    void noFreeShippingBelow75() {
        ShoppingCart sc = new ShoppingCart();
        sc.setCartItemTotal(74.99);
        sc.setShippingTotal(6.99);
        promoService.applyShippingPromotions(sc);
        assertEquals(6.99, sc.getShippingTotal());
        assertEquals(0, sc.getShippingPromoSavings());
    }
}
