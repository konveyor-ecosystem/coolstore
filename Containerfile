# CoolStore Monolith — Quarkus 3.18.4 / Java 21
# Multi-stage build on Red Hat UBI8 OpenJDK images (OpenShift / Podman / Docker compatible).
#
# Build:  podman build -t coolstore-monolith:latest -f Containerfile .
# Scan:   trivy image --severity HIGH,CRITICAL coolstore-monolith:latest
# Run:    see podman-compose.yml (app + PostgreSQL + Keycloak + AMQ Broker)

########################################################################
# Stage 1 — builder
# ubi8/openjdk-21 ships JDK 21 + Maven 3.9 (Red Hat Java builder image).
# The vendored project-local Maven repository provides
# com.enterprise:audit-logging-library:2.0.0 (no system-scoped deps).
# Characterization tests run during the build (plain JUnit, no infra).
########################################################################
FROM registry.access.redhat.com/ubi8/openjdk-21:1.23 AS builder
WORKDIR /project

# Dependency layer (cached across source-only changes)
COPY pom.xml ./
COPY local-maven-repo ./local-maven-repo

# Source + build (tests run: ShippingServiceTest, PromoServiceTest)
COPY src ./src
RUN mvn -q clean package

########################################################################
# Stage 2 — runtime
# ubi8/openjdk-21-runtime is the JRE-only variant: smaller attack surface,
# no build tools. Default non-root user 185 (jboss). Fast-jar layout.
########################################################################
FROM registry.access.redhat.com/ubi8/openjdk-21-runtime:1.23

LABEL io.k8s.description="CoolStore monolith (Quarkus 3.18.4 / Java 21)" \
      io.k8s.display-name="CoolStore Monolith" \
      io.openshift.expose-services="8080:http" \
      io.openshift.tags="quarkus,java21,ubi8" \
      maintainer="MigIQ containerization"

ENV JAVA_OPTS_APPEND="-Dquarkus.http.host=0.0.0.0 -Djava.util.logging.manager=org.jboss.logmanager.LogManager"

COPY --from=builder --chown=185:0 /project/target/quarkus-app /deployments/quarkus-app

# Security: non-root (uid 185, standard for UBI openjdk images)
USER 185

EXPOSE 8080

# Local-run health gate (OpenShift uses the Deployment liveness/readiness probes)
HEALTHCHECK --interval=30s --timeout=3s --start-period=40s --retries=3 \
  CMD curl -fsS http://localhost:8080/q/health/live || exit 1

ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS_APPEND -jar /deployments/quarkus-app/quarkus-run.jar"]
