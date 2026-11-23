package dev.cncf.benchmark.webflux.controller;

import dev.cncf.benchmark.webflux.dto.AggregatedResponse;
import dev.cncf.benchmark.webflux.dto.ServiceResponse;
import dev.cncf.benchmark.webflux.model.Product;
import dev.cncf.benchmark.webflux.repository.ProductRepository;
import dev.cncf.benchmark.webflux.service.DownstreamService;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.MediaType;
import org.springframework.http.codec.ServerSentEvent;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import reactor.core.publisher.Flux;
import reactor.core.publisher.Mono;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.util.List;
import java.util.concurrent.ThreadLocalRandom;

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

    private final int sseDefaultEvents;
    private final long sseDefaultIntervalMs;
    private final int sseDefaultPayloadBytes;
    private final double dbSimulatedLatencySeconds;

    public BenchmarkController(DownstreamService downstreamService,
                               ProductRepository productRepository,
                               @Value("${benchmark.sse.events:200}") int sseDefaultEvents,
                               @Value("${benchmark.sse.interval-ms:25}") long sseDefaultIntervalMs,
                               @Value("${benchmark.sse.payload-bytes:400}") int sseDefaultPayloadBytes,
                               @Value("${benchmark.db.simulated-latency-ms:20}") long dbSimulatedLatencyMs) {
        this.downstreamService = downstreamService;
        this.productRepository = productRepository;
        this.sseDefaultEvents = sseDefaultEvents;
        this.sseDefaultIntervalMs = sseDefaultIntervalMs;
        this.sseDefaultPayloadBytes = sseDefaultPayloadBytes;
        this.dbSimulatedLatencySeconds = dbSimulatedLatencyMs / 1000.0;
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
    // Same query as MVC: indexed range read + server-side pg_sleep so the
    // CONNECTION POOL is the bottleneck (capacity = poolSize / latency).
    // ─────────────────────────────────────────────
    @GetMapping("/db-read")
    public Flux<Product> dbRead() {
        return Flux.defer(() -> {
            long fromId = ThreadLocalRandom.current().nextLong(1, 992);
            return productRepository.findProductRangeWithLatency(fromId, fromId + 9, dbSimulatedLatencySeconds);
        });
    }

    // ─────────────────────────────────────────────
    // Scenario 4: SSE Streaming (demand-driven)
    //   - Flux.range is a cold, demand-driven source: element i+1 is NOT
    //     generated until the subscriber (Netty write path) requests it.
    //   - delayElements paces emission; a slow client simply delays demand.
    //   - Same parameters/defaults as the MVC variants (events, intervalMs,
    //     payloadBytes) so the comparison is apples to apples.
    // (The old Flux.interval + onBackpressureDrop was time-driven, not
    //  demand-driven: it silently DROPPED events for slow clients.)
    // ─────────────────────────────────────────────
    @GetMapping(value = "/stream", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public Flux<ServerSentEvent<String>> stream(@RequestParam(required = false) Integer events,
                                                @RequestParam(required = false) Long intervalMs,
                                                @RequestParam(required = false) Integer payloadBytes) {
        final int n = clamp(events, sseDefaultEvents, 1, 100_000);
        final long interval = clamp(intervalMs, sseDefaultIntervalMs, 0, 10_000);
        final String padding = "X".repeat(clamp(payloadBytes, sseDefaultPayloadBytes, 0, 65_536));

        Flux<Integer> source = Flux.range(0, n);
        if (interval > 0) {
            source = source.delayElements(Duration.ofMillis(interval));
        }
        return source.map(seq -> ServerSentEvent.<String>builder()
                .id(String.valueOf(seq))
                .event("message")
                .data("chunk-" + seq + "-" + System.currentTimeMillis() + "-" + padding)
                .build());
    }

    private static int clamp(Integer value, int defaultValue, int min, int max) {
        int v = value == null ? defaultValue : value;
        return Math.max(min, Math.min(max, v));
    }

    private static long clamp(Long value, long defaultValue, long min, long max) {
        long v = value == null ? defaultValue : value;
        return Math.max(min, Math.min(max, v));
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
