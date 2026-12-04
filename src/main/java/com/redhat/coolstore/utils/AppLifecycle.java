package com.redhat.coolstore.utils;

import jakarta.enterprise.context.ApplicationScoped;
import jakarta.enterprise.event.Observes;
import jakarta.inject.Inject;

import org.jboss.logging.Logger;

import io.quarkus.runtime.ShutdownEvent;
import io.quarkus.runtime.StartupEvent;

/**
 * Replaces the WebLogic ApplicationLifecycleListener (StartupListener) and the
 * @Singleton @Startup DataBaseMigrationStartup (Flyway now runs at startup via
 * quarkus.flyway.migrate-at-start). Logs the same lifecycle markers.
 */
@ApplicationScoped
public class AppLifecycle {

    @Inject
    Logger log;

    void onStart(@Observes StartupEvent ev) {
        log.info("AppListener(postStart)");
    }

    void onStop(@Observes ShutdownEvent ev) {
        log.info("AppListener(preStop)");
    }
}
