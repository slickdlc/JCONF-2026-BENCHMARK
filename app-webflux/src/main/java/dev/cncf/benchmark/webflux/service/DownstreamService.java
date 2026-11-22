package dev.cncf.benchmark.webflux.service;

import dev.cncf.benchmark.webflux.dto.ServiceResponse;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.core.publisher.Mono;

/**
 * Calls downstream mock services (WireMock) using the non-blocking WebClient.
 * This is the reactive counterpart of RestClient used in the MVC variants.
 */
@Service
public class DownstreamService {

    private final WebClient webClient;

    public DownstreamService(@Value("${downstream.base-url}") String baseUrl) {
        this.webClient = WebClient.builder()
                .baseUrl(baseUrl)
                .build();
    }

    public Mono<ServiceResponse> callServiceA() {
        return webClient.get()
                .uri("/service-a")
                .retrieve()
                .bodyToMono(ServiceResponse.class);
    }

    public Mono<ServiceResponse> callServiceB() {
        return webClient.get()
                .uri("/service-b")
                .retrieve()
                .bodyToMono(ServiceResponse.class);
    }

    public Mono<ServiceResponse> callServiceC() {
        return webClient.get()
                .uri("/service-c")
                .retrieve()
                .bodyToMono(ServiceResponse.class);
    }
}
