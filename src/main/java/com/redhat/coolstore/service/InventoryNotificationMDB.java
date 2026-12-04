package com.redhat.coolstore.service;

import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;

import org.eclipse.microprofile.reactive.messaging.Incoming;
import org.jboss.logging.Logger;

import com.redhat.coolstore.model.Order;
import com.redhat.coolstore.utils.Transformers;

import io.smallrye.reactive.messaging.annotations.Blocking;

/**
 * Migrated from a JMS MessageListener (with WebLogic JNDI client code:
 * WLInitialContextFactory, t3://localhost:7001, PortableRemoteObject.narrow -
 * all deleted) to a SmallRye Reactive Messaging consumer on the
 * 'orders-inventory' channel (same AMQP 'orders' multicast address).
 */
@ApplicationScoped
public class InventoryNotificationMDB {

    private static final Logger log = Logger.getLogger(InventoryNotificationMDB.class);

    private static final int LOW_THRESHOLD = 50;

    @Inject
    private CatalogService catalogService;

    @Incoming("orders-inventory")
    @Blocking
    public void onMessage(String orderStr) {
        log.info("received message inventory");
        Order order = Transformers.jsonToOrder(orderStr);
        order.getItemList().forEach(orderItem -> {
            int old_quantity = catalogService.getCatalogItemById(orderItem.getProductId()).getInventory().getQuantity();
            int new_quantity = old_quantity - orderItem.getQuantity();
            if (new_quantity < LOW_THRESHOLD) {
                log.warnf("Inventory for item %s is below threshold (%d), contact supplier!",
                        orderItem.getProductId(), LOW_THRESHOLD);
            } else {
                orderItem.setQuantity(new_quantity);
            }
        });
    }
}
