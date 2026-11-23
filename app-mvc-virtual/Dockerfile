# syntax=docker/dockerfile:1
# Layered Spring Boot image (JDK 25 LTS, pinned patch release).
# The fat JAR is split into layers ordered by change frequency, so a code change
# only re-uploads the tiny 'application' layer (~40 KB) instead of the 54 MB JAR:
#   dependencies (~54 MB, changes only when pom.xml changes) -> pushed once
#   spring-boot-loader, snapshot-dependencies -> rarely change
#   application (BOOT-INF/classes)            -> changes on every commit
FROM eclipse-temurin:25.0.5.1_2-jre-noble AS extract
WORKDIR /build
COPY target/*.jar app.jar
RUN java -Djarmode=tools -jar app.jar extract --layers --destination extracted

FROM eclipse-temurin:25.0.5.1_2-jre-noble
WORKDIR /app
COPY --from=extract /build/extracted/dependencies/ ./
COPY --from=extract /build/extracted/spring-boot-loader/ ./
COPY --from=extract /build/extracted/snapshot-dependencies/ ./
COPY --from=extract /build/extracted/application/ ./
EXPOSE 8082

# JVM flags MUST be identical across the 3 variants; override JAVA_OPTS from
# K8s/compose. No preview features (the benchmark measures GA Java only).
# Pinning is observed via Micrometer jvm.threads.virtual.pinned (JFR-based) in ALL
# variants; -Djdk.tracePinnedThreads no longer exists in JDK 24+.
ENV JAVA_OPTS="-XX:+UseG1GC -XX:InitialRAMPercentage=50 -XX:MaxRAMPercentage=75 -Xlog:gc*:file=/tmp/gc.log:time,uptime:filecount=2,filesize=20m"

# Run as non-root (uid 1000 = 'ubuntu' in the noble base image).
USER 1000:1000

ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar app.jar"]