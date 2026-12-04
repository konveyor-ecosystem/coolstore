package com.redhat.coolstore.utils;

import jakarta.enterprise.context.ApplicationScoped;
import jakarta.enterprise.event.Observes;
import jakarta.enterprise.event.Startup;
import jakarta.enterprise.event.Shutdown;

import org.jboss.logging.Logger;

/**
 * Migrated from the WebLogic ApplicationLifecycleListener (weblogic.application
 * shim classes deleted) to a Quarkus/ArC lifecycle observer.
 */
@ApplicationScoped
public class StartupListener {

    private static final Logger log = Logger.getLogger(StartupListener.class);

    void onStart(@Observes Startup event) {
        log.info("AppListener(postStart)");
    }

    void onStop(@Observes Shutdown event) {
        log.info("AppListener(preStop)");
    }
}
