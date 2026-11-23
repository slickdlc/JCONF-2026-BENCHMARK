FROM eclipse-temurin:21-jre
WORKDIR /app
COPY target/*.jar app.jar
EXPOSE 8082

# JFR enabled for virtual thread pinning detection; --enable-preview required for StructuredTaskScope in Java 21
ENV JAVA_OPTS="--enable-preview -XX:+UseZGC -Xms64m -Xmx256m -XX:StartFlightRecording=filename=/tmp/vt-recording.jfr,settings=profile,dumponexit=true"

ENTRYPOINT ["sh", "-c", "java $JAVA_OPTS -jar app.jar"]
