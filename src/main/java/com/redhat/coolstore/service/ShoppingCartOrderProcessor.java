package com.redhat.coolstore.service;

import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;

import org.eclipse.microprofile.reactive.messaging.Channel;
import org.eclipse.microprofile.reactive.messaging.Emitter;
import org.jboss.logging.Logger;

import com.redhat.coolstore.model.ShoppingCart;
import com.redhat.coolstore.utils.Transformers;

/**
 * Migrated from a JMS producer (JMSContext + Topic lookup java:/topic/orders)
 * to a SmallRye Reactive Messaging emitter on the 'order-events' channel
 * (bound to the AMQP 'orders' multicast address on AMQ Broker).
 */
@ApplicationScoped
public class ShoppingCartOrderProcessor {

    private static final Logger log = Logger.getLogger(ShoppingCartOrderProcessor.class);

    @Inject
    @Channel("order-events")
    private Emitter<String> orderEmitter;

    public void process(ShoppingCart cart) {
        log.info("Sending order from processor: ");
        orderEmitter.send(Transformers.shoppingCartToJson(cart));
    }
}
