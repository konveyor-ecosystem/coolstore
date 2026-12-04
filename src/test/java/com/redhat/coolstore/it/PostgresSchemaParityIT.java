package com.redhat.coolstore.it;

import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.Test;
import org.testcontainers.DockerClientFactory;
import org.testcontainers.containers.PostgreSQLContainer;

import java.sql.*;
import java.util.*;

import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

/** Schema parity check against real PostgreSQL via Flyway V1_1/V1_2 (task 2.5). Skips when Docker is unavailable. */
class PostgresSchemaParityIT {

    static PostgreSQLContainer<?> postgres;

    @BeforeAll
    static void start() {
        assumeTrue(dockerAvailable(), "Docker not available - PostgreSQL parity check skipped");
        postgres = new PostgreSQLContainer<>("postgres:15-alpine");
        postgres.start();
        org.flywaydb.core.Flyway.configure()
                .dataSource(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())
                .locations("classpath:db/migration")
                .load().migrate();
    }

    static boolean dockerAvailable() {
        try { DockerClientFactory.instance().client(); return true; } catch (Throwable t) { return false; }
    }

    @Test
    void flywaySchemaMatchesBaseline() throws Exception {
        try (Connection c = DriverManager.getConnection(postgres.getJdbcUrl(), postgres.getUsername(), postgres.getPassword())) {
            Set<String> tables = tables(c, "BASE TABLE");
            assertTrue(tables.containsAll(List.of("inventory", "orders", "order_items", "product_catalog")), "tables: " + tables);
            Set<String> sequences = tables(c, "SEQUENCE");
            assertTrue(sequences.contains("hibernate_sequence"), "sequences: " + sequences);
            Set<String> columns = columns(c, "product_catalog");
            assertTrue(columns.containsAll(List.of("itemid", "description", "name", "price")), "columns: " + columns);
            // initial data (V1_2) present
            try (Statement s = c.createStatement(); ResultSet rs = s.executeQuery("select count(*) from product_catalog")) {
                assertTrue(rs.next() && rs.getInt(1) == 9, "expected 9 catalog items");
            }
        }
    }

    private Set<String> tables(Connection c, String type) throws SQLException {
        Set<String> out = new HashSet<>();
        try (ResultSet rs = c.getMetaData().getTables(null, "public", null, new String[]{type})) {
            while (rs.next()) out.add(rs.getString(3).toLowerCase());
        }
        return out;
    }

    private Set<String> columns(Connection c, String table) throws SQLException {
        Set<String> out = new HashSet<>();
        try (ResultSet rs = c.getMetaData().getColumns(null, "public", table, null)) {
            while (rs.next()) out.add(rs.getString(4).toLowerCase());
        }
        return out;
    }
}
