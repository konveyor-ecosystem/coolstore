# CoolStore Monolith - multi-stage container build (Podman/Docker compatible)
# Stage 1: build with Maven + JDK 21 (uses committed local-maven-repo for audit-logging-library 2.0.0)
FROM maven:3.9-eclipse-temurin-21 AS builder
WORKDIR /project
COPY pom.xml local-maven-repo ./local-maven-repo/../
COPY local-maven-repo ./local-maven-repo
COPY src ./src
RUN mvn -q clean package -DskipTests

# Stage 2: runtime on Red Hat UBI8 OpenJDK 21, non-root user (185)
FROM registry.access.redhat.com/ubi8/openjdk-21:latest
LABEL io.k8s.description="CoolStore monolith (Quarkus 3 / Java 21)" io.openshift.expose-services="8080:http"
COPY --from=builder /project/target/quarkus-app /deployments/quarkus-app
USER 185
EXPOSE 8080
ENV JAVA_OPTS_APPEND="-Dquarkus.http.host=0.0.0.0 -Djava.util.logging.manager=org.jboss.logmanager.LogManager"
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS_APPEND -jar /deployments/quarkus-app/quarkus-run.jar"]
# Image scanning (Trivy): podman build -t coolstore-monolith . && trivy image --severity HIGH,CRITICAL coolstore-monolith
