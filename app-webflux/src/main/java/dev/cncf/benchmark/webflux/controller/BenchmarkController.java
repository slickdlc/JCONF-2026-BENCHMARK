package dev.cncf.benchmark.webflux.controller;

import dev.cncf.benchmark.webflux.dto.AggregatedResponse;
import dev.cncf.benchmark.webflux.dto.ServiceResponse;
import dev.cncf.benchmark.webflux.model.Product;
import dev.cncf.benchmark.webflux.repository.ProductRepository;
import dev.cncf.benchmark.webflux.service.DownstreamService;
import org.springframework.http.MediaType;
import org.springframework.http.codec.ServerSentEvent;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.util.List;

/**
 * Benchmark controller for the WebFlux variant.
 *
 * Key differences from MVC controllers:
 *   - Returns Mono/Flux instead of blocking types
 *   - Uses Mono.zip() for parallel downstream calls
 *   - SSE streaming uses Flux with built-in backpressure
 *   - DB queries use R2DBC (non-blocking)
 */
@RestController
@RequestMapping("/api")
public class BenchmarkController {

    private final DownstreamService downstreamService;
    private final ProductRepository productRepository;

    public BenchmarkController(DownstreamService downstreamService,
                               ProductRepository productRepository) {
        this.downstreamService = downstreamService;
        this.productRepository = productRepository;
    }

    // ─────────────────────────────────────────────
    // Scenario 1: I/O-bound (3 parallel HTTP calls)
    // Mono.zip() runs all 3 calls concurrently
    // ─────────────────────────────────────────────
    @GetMapping("/aggregate")
    public Mono<AggregatedResponse> aggregate() {
        long start = System.currentTimeMillis();

        return Mono.zip(
                downstreamService.callServiceA(),
                downstreamService.callServiceB(),
                downstreamService.callServiceC()
        ).map(tuple -> {
            List<ServiceResponse> results = List.of(
                    tuple.getT1(),
                    tuple.getT2(),
                    tuple.getT3()
            );
            long elapsed = System.currentTimeMillis() - start;
            String threadInfo = "reactive | " + Thread.currentThread().getName()
                    + " | isVirtual=" + Thread.currentThread().isVirtual();
            return new AggregatedResponse(results, elapsed, threadInfo);
        });
    }

    // ─────────────────────────────────────────────
    // Scenario 2: CPU-bound (heavy hashing)
    // Wrapped in Mono.fromCallable to avoid blocking event loop
    // ─────────────────────────────────────────────
    @GetMapping("/compute")
    public Mono<String> compute() {
        return Mono.fromCallable(() -> {
            String data = "benchmark-payload-" + System.nanoTime();
            try {
                MessageDigest digest = MessageDigest.getInstance("SHA-256");
                byte[] hash = data.getBytes(StandardCharsets.UTF_8);
                for (int i = 0; i < 10_000; i++) {
                    hash = digest.digest(hash);
                }
                return bytesToHex(hash);
            } catch (NoSuchAlgorithmException e) {
                throw new RuntimeException(e);
            }
        }).subscribeOn(reactor.core.scheduler.Schedulers.parallel());
    }

    // ─────────────────────────────────────────────
    // Scenario 3: DB-bound (R2DBC, non-blocking)
    // ─────────────────────────────────────────────
    @GetMapping("/db-read")
    public Flux<Product> dbRead() {
        return productRepository.findRandomProducts();
    }

    // ─────────────────────────────────────────────
    // Scenario 4: SSE Streaming (native backpressure)
    // This is where WebFlux truly shines:
    //   - Demand-driven: events only produced when client signals readiness
    //   - onBackpressureDrop: gracefully discards if client is too slow
    //   - 1ms interval with ~512B payload to match MVC variants
    // ─────────────────────────────────────────────
    @GetMapping(value = "/stream", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public Flux<ServerSentEvent<String>> stream() {
        return Flux.interval(Duration.ofMillis(1))
                .take(1000)
                .onBackpressureDrop(dropped ->
                        System.out.println("Dropped due to backpressure: " + dropped))
                .map(seq -> ServerSentEvent.<String>builder()
                        .id(String.valueOf(seq))
                        .event("message")
                        .data("chunk-" + seq + "-" + System.currentTimeMillis()
                                + "-" + "X".repeat(400))
                        .build());
    }

    // ─── Helper ───
    private static String bytesToHex(byte[] bytes) {
        StringBuilder sb = new StringBuilder(bytes.length * 2);
        for (byte b : bytes) {
            sb.append(String.format("%02x", b));
        }
        return sb.toString();
    }
}
