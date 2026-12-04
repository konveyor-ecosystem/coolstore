package com.redhat.coolstore.service;

import com.enterprise.audit.logging.config.AuditConfiguration;
import com.enterprise.audit.logging.exception.AuditLoggingException;
import com.enterprise.audit.logging.service.FileSystemAuditLogger;
import com.redhat.coolstore.model.Order;

import java.util.List;

import jakarta.annotation.PostConstruct;
import jakarta.annotation.PreDestroy;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;
import jakarta.persistence.EntityManager;
import jakarta.persistence.criteria.CriteriaBuilder;
import jakarta.persistence.criteria.CriteriaQuery;
import jakarta.persistence.criteria.Root;
import jakarta.transaction.Transactional;

import org.eclipse.microprofile.config.inject.ConfigProperty;

/** Formerly @Stateless EJB; now an @ApplicationScoped CDI bean with vendored audit logging. */
@ApplicationScoped
public class OrderService {

    @Inject
    EntityManager em;

    @ConfigProperty(name = "audit.logging.directory", defaultValue = "./device-inventory-audit-logs")
    String auditLogDirectory;

    @ConfigProperty(name = "audit.logging.auto-create-directory", defaultValue = "true")
    boolean autoCreateAuditDirectory;

    private FileSystemAuditLogger auditLogger;

    @Transactional
    public void save(Order order) {
        em.persist(order);
    }

    public List<Order> getOrders() {
        CriteriaBuilder cb = em.getCriteriaBuilder();
        CriteriaQuery<Order> criteria = cb.createQuery(Order.class);
        Root<Order> member = criteria.from(Order.class);
        criteria.select(member);
        return em.createQuery(criteria).getResultList();
    }

    public Order getOrderById(long id) {
        return em.find(Order.class, id);
    }

    @PostConstruct
    public void init() throws AuditLoggingException {
        AuditConfiguration config = new AuditConfiguration();
        config.setLogDirectory(auditLogDirectory);
        config.setAutoCreateDirectory(autoCreateAuditDirectory);
        auditLogger = new FileSystemAuditLogger(config);
    }

    @PreDestroy
    public void cleanup() throws AuditLoggingException {
        if (auditLogger != null) {
            auditLogger.close();
        }
    }
}
