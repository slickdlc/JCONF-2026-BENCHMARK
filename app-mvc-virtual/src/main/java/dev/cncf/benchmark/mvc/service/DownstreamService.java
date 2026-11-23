package dev.cncf.benchmark.mvc.service;

import dev.cncf.benchmark.mvc.dto.ServiceResponse;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.client.JdkClientHttpRequestFactory;
import org.springframework.stereotype.Service;
import org.springframework.web.client.RestClient;

import java.net.http.HttpClient;
import java.time.Duration;

/**
 * Calls downstream mock services (WireMock) using the synchronous RestClient.
 * Works identically on platform threads and virtual threads — the magic
 * happens at the thread-scheduling level, not in our code.
 *
 * The HTTP client is configured EXPLICITLY (JDK HttpClient, HTTP/1.1, explicit
 * timeouts) so that the three variants are comparable: WebFlux uses Reactor Netty
 * with the same timeouts. Without this, RestClient silently picks whatever client
 * is on the classpath and the JDK client tries an h2c upgrade on every connection.
 */
@Service
public class DownstreamService {

    private final RestClient restClient;

    public DownstreamService(@Value("${downstream.base-url}") String baseUrl,
                             @Value("${downstream.connect-timeout-ms:2000}") long connectTimeoutMs,
                             @Value("${downstream.read-timeout-ms:5000}") long readTimeoutMs) {
        HttpClient httpClient = HttpClient.newBuilder()
                .version(HttpClient.Version.HTTP_1_1)
                .connectTimeout(Duration.ofMillis(connectTimeoutMs))
                .build();
        JdkClientHttpRequestFactory requestFactory = new JdkClientHttpRequestFactory(httpClient);
        requestFactory.setReadTimeout(Duration.ofMillis(readTimeoutMs));

        this.restClient = RestClient.builder()
                .baseUrl(baseUrl)
                .requestFactory(requestFactory)
                .build();
    }

    public ServiceResponse callServiceA() {
        return restClient.get()
                .uri("/service-a")
                .retrieve()
                .body(ServiceResponse.class);
    }

    public ServiceResponse callServiceB() {
        return restClient.get()
                .uri("/service-b")
                .retrieve()
                .body(ServiceResponse.class);
    }

    public ServiceResponse callServiceC() {
        return restClient.get()
                .uri("/service-c")
                .retrieve()
                .body(ServiceResponse.class);
    }
}
