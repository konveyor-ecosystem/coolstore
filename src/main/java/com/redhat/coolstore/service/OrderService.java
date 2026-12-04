package com.redhat.coolstore.service;

import com.enterprise.audit.logging.config.AuditConfiguration;
import com.enterprise.audit.logging.model.AuditContext;
import com.enterprise.audit.logging.model.AuditEvent;
import com.enterprise.audit.logging.model.AuditResult;
import com.enterprise.audit.logging.service.StreamableAuditLogger;
import com.redhat.coolstore.model.Order;

import jakarta.annotation.PostConstruct;
import jakarta.annotation.PreDestroy;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;
import jakarta.persistence.EntityManager;
import jakarta.persistence.criteria.CriteriaBuilder;
import jakarta.persistence.criteria.CriteriaQuery;
import jakarta.persistence.criteria.Root;
import jakarta.transaction.Transactional;

import java.time.Instant;
import java.util.List;
import java.util.Map;

import org.eclipse.microprofile.config.inject.ConfigProperty;

/**
 * Order service migrated to ArC CDI. Audit logging upgraded to
 * audit-logging-library 2.0.0: AuditEvent is a Java record (no builder) and
 * events are streamed over TCP via StreamableAuditLogger instead of being
 * written to a local directory (FileSystemAuditLogger, removed).
 */
@ApplicationScoped
public class OrderService {

  @Inject
  private EntityManager em;

  @ConfigProperty(name = "audit.stream.host", defaultValue = "localhost")
  String auditStreamHost;

  @ConfigProperty(name = "audit.stream.port", defaultValue = "9999")
  int auditStreamPort;

  private StreamableAuditLogger auditLogger;

  @PostConstruct
  public void init() {
    AuditConfiguration config = new AuditConfiguration();
    config.setStreamHost(auditStreamHost);
    config.setStreamPort(auditStreamPort);
    auditLogger = new StreamableAuditLogger(config);
  }

  @PreDestroy
  public void cleanup() {
    if (auditLogger != null) {
      auditLogger.close();
    }
  }

  @Transactional
  public void save(Order order) {
    em.persist(order);

    // audit-logging-library 2.0.0: direct record instantiation (no builder)
    AuditEvent event = new AuditEvent(
        Instant.now(),
        "ORDER_CREATED",
        AuditContext.getUserId(),
        AuditContext.getSessionId(),
        "coolstore-monolith",
        "OrderService",
        "ORDER_CREATE",
        "order/" + order.getOrderId(),
        AuditResult.SUCCESS,
        "Order persisted: " + order.getOrderId(),
        Map.of(
            "orderId", order.getOrderId(),
            "orderValue", order.getOrderValue(),
            "itemCount", order.getItemList().size()),
        AuditContext.getCorrelationId(),
        AuditContext.getSourceIp(),
        AuditContext.getUserAgent());
    auditLogger.logEventAsyncSafe(event);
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
}
