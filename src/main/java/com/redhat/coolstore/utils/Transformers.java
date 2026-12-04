package com.redhat.coolstore.utils;

import com.redhat.coolstore.model.CatalogItemEntity;
import com.redhat.coolstore.model.Order;
import com.redhat.coolstore.model.OrderItem;
import com.redhat.coolstore.model.Product;
import com.redhat.coolstore.model.ShoppingCart;
import java.io.StringReader;
import java.io.StringWriter;
import java.util.ArrayList;
import java.util.List;
import jakarta.json.Json;
import jakarta.json.JsonArray;
import jakarta.json.JsonArrayBuilder;
import jakarta.json.JsonObject;
import jakarta.json.JsonReader;
import jakarta.json.JsonWriter;

import java.util.concurrent.ThreadLocalRandom;
import java.util.logging.Logger;

/**
 * Migrated from javax.json to jakarta.json (Quarkus JSON-P).
 * Taint-flow remediation (rgctl --with-taint finding): jsonToOrder() consumes
 * externally-controlled JMS/AMQP payloads; input is now validated and bounded
 * before it reaches the persistence sink (Order -> EntityManager.persist).
 */
public class Transformers {

    private static final String[] RANDOM_NAMES = {"Sven Karlsson","Johan Andersson","Karl Svensson","Anders Johansson","Stefan Olson","Martin Ericsson"};
    private static final String[] RANDOM_EMAILS = {"sven@gmail.com","johan@gmail.com","karl@gmail.com","anders@gmail.com","stefan@gmail.com","martin@gmail.com"};

    /** Taint remediation bounds for untrusted order payloads. */
    private static final int MAX_ITEMS = 100;
    private static final int MAX_QUANTITY = 10_000;
    private static final int MAX_STRING_LENGTH = 256;

    private static Logger log = Logger.getLogger(Transformers.class.getName());

    public static Product toProduct(CatalogItemEntity entity) {
        Product prod = new Product();
        prod.setItemId(entity.getItemId());
        prod.setName(entity.getName());
        prod.setDesc(entity.getDesc());
        prod.setPrice(entity.getPrice());
        if (entity.getInventory() != null) {
            prod.setLocation(entity.getInventory().getLocation());
            prod.setLink(entity.getInventory().getLink());
            prod.setQuantity(entity.getInventory().getQuantity());
        } else {
            log.warning("Inventory for " + entity.getName() + "[" + entity.getItemId()+ "] unknown and missing");
        }
        return prod;
    }

    public static String shoppingCartToJson(ShoppingCart cart) {
        JsonArrayBuilder cartItems = Json.createArrayBuilder();
        cart.getShoppingCartItemList().forEach(item -> {
            cartItems.add(Json.createObjectBuilder()
                .add("productSku",item.getProduct().getItemId())
                .add("quantity",item.getQuantity())
            );
        });

        int randomNameAndEmailIndex = ThreadLocalRandom.current().nextInt(RANDOM_NAMES.length);

        JsonObject jsonObject = Json.createObjectBuilder()
            .add("orderValue", Double.valueOf(cart.getCartTotal()))
            .add("customerName",RANDOM_NAMES[randomNameAndEmailIndex])
            .add("customerEmail",RANDOM_EMAILS[randomNameAndEmailIndex])
            .add("retailPrice", cart.getShoppingCartItemList().stream().mapToDouble(i -> i.getQuantity()*i.getPrice()).sum())
            .add("discount", Double.valueOf(cart.getCartItemPromoSavings()))
            .add("shippingFee", Double.valueOf(cart.getShippingTotal()))
            .add("shippingDiscount", Double.valueOf(cart.getShippingPromoSavings()))
            .add("items",cartItems)
            .build();
        StringWriter w = new StringWriter();
        try (JsonWriter writer = Json.createWriter(w)) {
            writer.write(jsonObject);
        }
        return w.toString();
    }

    public static Order jsonToOrder(String json) {
        if (json == null) {
            throw new IllegalArgumentException("order payload must not be null");
        }
        JsonReader jsonReader = Json.createReader(new StringReader(json));
        JsonObject rootObject = jsonReader.readObject();
        Order order = new Order();
        order.setCustomerName(boundedString(rootObject, "customerName"));
        order.setCustomerEmail(boundedString(rootObject, "customerEmail"));
        order.setOrderValue(rootObject.getJsonNumber("orderValue").doubleValue());
        order.setRetailPrice(rootObject.getJsonNumber("retailPrice").doubleValue());
        order.setDiscount(rootObject.getJsonNumber("discount").doubleValue());
        order.setShippingFee(rootObject.getJsonNumber("shippingFee").doubleValue());
        order.setShippingDiscount(rootObject.getJsonNumber("shippingDiscount").doubleValue());
        JsonArray jsonItems = rootObject.getJsonArray("items");
        if (jsonItems == null || jsonItems.size() > MAX_ITEMS) {
            throw new IllegalArgumentException("order payload must contain between 0 and " + MAX_ITEMS + " items");
        }
        List<OrderItem> items = new ArrayList<OrderItem>(jsonItems.size());
        for (JsonObject jsonItem : jsonItems.getValuesAs(JsonObject.class)) {
            int quantity = jsonItem.getInt("quantity");
            if (quantity < 0 || quantity > MAX_QUANTITY) {
                throw new IllegalArgumentException("order item quantity out of bounds: " + quantity);
            }
            OrderItem oi = new OrderItem();
            oi.setProductId(boundedString(jsonItem, "productSku"));
            oi.setQuantity(quantity);
            items.add(oi);
        }
        order.setItemList(items);
        return order;
    }

    private static String boundedString(JsonObject object, String key) {
        String value = object.getString(key, "");
        if (value.length() > MAX_STRING_LENGTH) {
            throw new IllegalArgumentException(key + " exceeds " + MAX_STRING_LENGTH + " characters");
        }
        return value;
    }
}
