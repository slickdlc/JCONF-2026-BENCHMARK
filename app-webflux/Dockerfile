FROM eclipse-temurin:21-jre
WORKDIR /app
COPY target/*.jar app.jar
EXPOSE 8083

# JVM flags MUST be identical across the 3 variants (only --enable-preview differs,
# and only because StructuredTaskScope needs it in JDK 21). Override JAVA_OPTS from
# K8s/compose; do NOT also set heap/GC via JAVA_TOOL_OPTIONS (command line wins).
ENV JAVA_OPTS="-XX:+UseG1GC -XX:InitialRAMPercentage=50 -XX:MaxRAMPercentage=75 -Xlog:gc*:file=/tmp/gc.log:time,uptime:filecount=2,filesize=20m"

ENTRYPOINT ["sh", "-c", "exec java $JAVA_OPTS -jar app.jar"]
