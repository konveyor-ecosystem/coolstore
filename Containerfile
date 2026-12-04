# Multi-stage build: Maven (JDK 17 builder) -> UBI8 OpenJDK 17 runtime
FROM registry.access.redhat.com/ubi8/openjdk-17:latest AS build
USER root
WORKDIR /project
COPY pom.xml .
COPY local-maven-repo/ local-maven-repo/
COPY src/ src/
RUN mvn -B -DskipTests clean package

FROM registry.access.redhat.com/ubi8/openjdk-17-runtime:latest
WORKDIR /deployments
COPY --from=build /project/target/quarkus-app/ /deployments/quarkus-app/
EXPOSE 8080
USER 185
ENV JAVA_OPTS="-Dquarkus.http.host=0.0.0.0 -Djava.util.logging.manager=org.jboss.logmanager.LogManager"
ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar /deployments/quarkus-app/quarkus-run.jar"]
