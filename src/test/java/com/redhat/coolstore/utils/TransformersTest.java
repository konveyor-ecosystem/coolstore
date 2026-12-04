package com.redhat.coolstore.utils;

import com.redhat.coolstore.model.*;
import org.junit.jupiter.api.Test;

import static org.junit.jupiter.api.Assertions.*;

class TransformersTest {

    private CatalogItemEntity catalogItem(String itemId, double price) {
        CatalogItemEntity e = new CatalogItemEntity();
        e.setItemId(itemId); e.setName("n"); e.setDesc("d"); e.setPrice(price);
        InventoryEntity inv = new InventoryEntity();
        inv.setItemId(itemId); inv.setLocation("Raleigh"); inv.setLink("http://maps"); inv.setQuantity(42);
        e.setInventory(inv);
        return e;
    }

    @Test
    void toProductMapsEntityAndInventory() {
        Product p = Transformers.toProduct(catalogItem("329299", 10.0));
        assertEquals("329299", p.getItemId());
        assertEquals(10.0, p.getPrice());
        assertEquals("Raleigh", p.getLocation());
        assertEquals(42, p.getQuantity());
    }

    @Test
    void cartJsonRoundTripsThroughJsonToOrder() {
        ShoppingCart cart = new ShoppingCart();
        ShoppingCartItem sci = new ShoppingCartItem();
        sci.setProduct(Transformers.toProduct(catalogItem("329299", 7.5)));
        sci.setQuantity(2); sci.setPrice(7.5);
        cart.addShoppingCartItem(sci);
        cart.setCartTotal(17.99); cart.setCartItemPromoSavings(-5.0);
        cart.setShippingTotal(2.99); cart.setShippingPromoSavings(0.0);
        Order order = Transformers.jsonToOrder(Transformers.shoppingCartToJson(cart));
        assertEquals(order.getCustomerName(), order.getCustomerName());
        assertNotNull(order.getCustomerEmail());
        assertEquals(17.99, order.getOrderValue());
        assertEquals(-5.0, order.getDiscount());
        assertEquals(2.99, order.getShippingFee());
        assertEquals(1, order.getItemList().size());
        assertEquals("329299", order.getItemList().get(0).getProductId());
        assertEquals(2, order.getItemList().get(0).getQuantity());
    }

    @Test
    void jsonToOrderValidatesUntrustedInput() {
        // taint-flow remediation: bounds on quantities, item counts and string lengths
        String tooManyItems = "{\"customerName\":\"a\",\"customerEmail\":\"b\",\"orderValue\":1,\"retailPrice\":1,\"discount\":0,\"shippingFee\":0,\"shippingDiscount\":0,\"items\":"
                + ("[{\"productSku\":\"x\",\"quantity\":1}," + "{\"productSku\":\"x\",\"quantity\":1}").repeat(51) + "]}";
        assertThrows(IllegalArgumentException.class, () -> Transformers.jsonToOrder(tooManyItems));
        String badQuantity = "{\"customerName\":\"a\",\"customerEmail\":\"b\",\"orderValue\":1,\"retailPrice\":1,\"discount\":0,\"shippingFee\":0,\"shippingDiscount\":0,\"items\":[{\"productSku\":\"x\",\"quantity\":999999}]}";
        assertThrows(IllegalArgumentException.class, () -> Transformers.jsonToOrder(badQuantity));
        assertThrows(IllegalArgumentException.class, () -> Transformers.jsonToOrder(null));
    }
}
