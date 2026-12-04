# CoolStore monolith (Quarkus 3.15 / Java 17) - hardened multi-stage build.
# Stage 1: UBI9 OpenJDK 17 builder (ships Maven) -> fast-jar in target/quarkus-app
# Stage 2: UBI9 OpenJDK 17 *runtime* (JRE only, smaller attack surface)
# Tag 1.18 pinned per mig-containerize hardening checklist (bump on base-image refresh).
FROM registry.access.redhat.com/ubi9/openjdk-17:1.18 AS build
USER root
WORKDIR /project

# Vendored audit-logging-library lives in the project-local Maven repo (see pom.xml
# <repositories>); copy it with pom.xml so the dependency layer stays cacheable.
COPY pom.xml .
COPY local-maven-repo/ local-maven-repo/

# Warm the dependency cache in a layer that only busts when pom.xml changes.
RUN mvn -B -q -DskipTests dependency:go-offline || true

# Application sources and package (tests skipped; run `mvn verify` in CI first).
COPY src/ src/
RUN mvn -B -DskipTests clean package

# --- Runtime stage ---------------------------------------------------------
FROM registry.access.redhat.com/ubi9/openjdk-17-runtime:1.18
WORKDIR /deployments

LABEL org.opencontainers.image.title="coolstore-monolith" \
      org.opencontainers.image.description="CoolStore monolith migrated from Java EE 7/EAP 7.4 to Quarkus 3.15/Java 17" \
      org.opencontainers.image.version="1.0.0-SNAPSHOT" \
      org.opencontainers.image.vendor="CoolStore demo" \
      org.opencontainers.image.source="https://github.com/konveyor-ecosystem/coolstore"

# Copy only runtime artifacts (fast-jar). Build tools, sources and the local
# Maven repo stay behind in the builder stage.
COPY --from=build /project/target/quarkus-app/ /deployments/quarkus-app/

# OpenShift-friendly ownership: arbitrary UIDs run as group 0.
RUN chown -R 1001:0 /deployments && chmod -R g+rwX /deployments

EXPOSE 8080

# Security: run as non-root (matches runAsUser: 1001 in openshift/deployment.yml)
USER 1001

# JAVA_OPTS is overridable at runtime (ConfigMap coolstore-config sets it);
# MaxRAMPercentage keeps the heap inside the container memory limit.
ENV JAVA_OPTS="-Dquarkus.http.host=0.0.0.0 -Djava.util.logging.manager=org.jboss.logmanager.LogManager -XX:MaxRAMPercentage=75.0"

# Quarkus smallrye-health endpoint (public path, see application.properties)
HEALTHCHECK --interval=30s --timeout=3s --start-period=40s --retries=3 \
  CMD curl -fsS http://localhost:8080/q/health || exit 1

ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar /deployments/quarkus-app/quarkus-run.jar"]
