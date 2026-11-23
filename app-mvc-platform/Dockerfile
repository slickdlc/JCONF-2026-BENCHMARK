# JDK 25 LTS, pinned patch release (Temurin 25.0.5.1+2) for reproducibility.
FROM eclipse-temurin:25.0.5.1_2-jre-noble
WORKDIR /app
COPY target/*.jar app.jar
EXPOSE 8081

# JVM flags MUST be identical across the 3 variants; override JAVA_OPTS from
# K8s/compose. No preview features (the benchmark measures GA Java only).
# Pinning is observed via Micrometer jvm.threads.virtual.pinned (JFR-based) in ALL
# variants; -Djdk.tracePinnedThreads no longer exists in JDK 24+.
ENV JAVA_OPTS="-XX:+UseG1GC -XX:InitialRAMPercentage=50 -XX:MaxRAMPercentage=75 -Xlog:gc*:file=/tmp/gc.log:time,uptime:filecount=2,filesize=20m"

# Run as non-root (uid 1000 = 'ubuntu' in the noble base image).
USER 1000:1000

ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar app.jar"]