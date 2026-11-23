package dev.cncf.benchmark.webflux.service;

import dev.cncf.benchmark.webflux.dto.ServiceResponse;
import io.netty.channel.ChannelOption;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.client.reactive.ReactorClientHttpConnector;
import org.springframework.stereotype.Service;
import org.springframework.web.reactive.function.client.WebClient;
import reactor.core.publisher.Mono;
import reactor.netty.http.client.HttpClient;
import reactor.netty.resources.ConnectionProvider;

import java.time.Duration;

/**
 * Calls downstream mock services (WireMock) using the non-blocking WebClient.
 * This is the reactive counterpart of RestClient used in the MVC variants.
 *
 * IMPORTANT (benchmark fairness): Reactor Netty's DEFAULT connection pool is
 * max(availableProcessors, 8) * 2 = 16 connections with a pending-acquire queue
 * of 2 * maxConnections. On a 2-vCPU pod that silently caps downstream
 * concurrency at 16 and rejects the rest with PoolAcquirePendingLimitException
 * (HTTP 500). The MVC variants use the JDK HttpClient, which has no connection cap.
 * We therefore size the pool explicitly and use the same timeouts as MVC.
 */
@Service
public class DownstreamService {

    private final WebClient webClient;

    public DownstreamService(@Value("${downstream.base-url}") String baseUrl,
                             @Value("${downstream.connect-timeout-ms:2000}") int connectTimeoutMs,
                             @Value("${downstream.read-timeout-ms:5000}") long readTimeoutMs,
                             @Value("${downstream.max-connections:1000}") int maxConnections) {
        ConnectionProvider provider = ConnectionProvider.builder("downstream")
                .maxConnections(maxConnections)
                .pendingAcquireMaxCount(-1) // unbounded queue, like the JDK client
                .pendingAcquireTimeout(Duration.ofMillis(readTimeoutMs))
                .build();

        HttpClient httpClient = HttpClient.create(provider)
                .option(ChannelOption.CONNECT_TIMEOUT_MILLIS, connectTimeoutMs)
                .responseTimeout(Duration.ofMillis(readTimeoutMs));

        this.webClient = WebClient.builder()
                .baseUrl(baseUrl)
                .clientConnector(new ReactorClientHttpConnector(httpClient))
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
