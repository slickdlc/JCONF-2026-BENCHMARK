package dev.cncf.benchmark.mvc.service;

import dev.cncf.benchmark.mvc.dto.ServiceResponse;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import org.springframework.web.client.RestClient;

/**
 * Calls downstream mock services (WireMock) using the synchronous RestClient.
 * Works identically on platform threads and virtual threads — the magic
 * happens at the thread-scheduling level, not in our code.
 */
@Service
public class DownstreamService {

    private final RestClient restClient;

    public DownstreamService(@Value("${downstream.base-url}") String baseUrl) {
        this.restClient = RestClient.builder()
                .baseUrl(baseUrl)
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
