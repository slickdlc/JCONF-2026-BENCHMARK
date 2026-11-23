FROM eclipse-temurin:21-jre
WORKDIR /app
COPY target/*.jar app.jar
EXPOSE 8082

# JVM flags MUST be identical across the 3 variants. --enable-preview is hard-wired in
# the ENTRYPOINT (required for StructuredTaskScope in JDK 21) so overriding JAVA_OPTS
# can never drop it. JFR is NOT enabled by default: it added overhead to this variant
# only. For pinning demos, add to JAVA_OPTS:
#   -XX:StartFlightRecording=filename=/tmp/vt.jfr,settings=default -Djdk.tracePinnedThreads=short
ENV JAVA_OPTS="-XX:+UseG1GC -XX:InitialRAMPercentage=50 -XX:MaxRAMPercentage=75 -Xlog:gc*:file=/tmp/gc.log:time,uptime:filecount=2,filesize=20m"

ENTRYPOINT ["sh", "-c", "exec java --enable-preview $JAVA_OPTS -jar app.jar"]
