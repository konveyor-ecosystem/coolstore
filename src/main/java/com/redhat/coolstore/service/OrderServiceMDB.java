package com.redhat.coolstore.service;

import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;
import jakarta.transaction.Transactional;

import org.eclipse.microprofile.reactive.messaging.Incoming;
import org.jboss.logging.Logger;

import com.redhat.coolstore.model.Order;
import com.redhat.coolstore.utils.Transformers;

import io.smallrye.reactive.messaging.annotations.Blocking;

/**
 * Migrated from a JMS @MessageDriven bean on topic/orders to a SmallRye
 * Reactive Messaging consumer on the 'orders' channel (AMQP / AMQ Broker).
 */
@ApplicationScoped
public class OrderServiceMDB {

    private static final Logger log = Logger.getLogger(OrderServiceMDB.class);

    @Inject
    OrderService orderService;

    @Inject
    CatalogService catalogService;

    @Incoming("orders")
    @Blocking
    @Transactional
    public void onMessage(String orderStr) {
        log.info("Received order: " + orderStr);
        Order order = Transformers.jsonToOrder(orderStr);
        log.info("Order object is " + order);
        orderService.save(order);
        order.getItemList().forEach(orderItem ->
                catalogService.updateInventoryItems(orderItem.getProductId(), orderItem.getQuantity()));
    }
}
