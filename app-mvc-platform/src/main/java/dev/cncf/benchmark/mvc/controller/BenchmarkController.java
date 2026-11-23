package dev.cncf.benchmark.mvc.controller;

import dev.cncf.benchmark.mvc.dto.AggregatedResponse;
import dev.cncf.benchmark.mvc.dto.ServiceResponse;
import dev.cncf.benchmark.mvc.model.Product;
import dev.cncf.benchmark.mvc.repository.ProductRepository;
import dev.cncf.benchmark.mvc.service.DownstreamService;
import jakarta.annotation.PreDestroy;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.servlet.mvc.method.annotation.SseEmitter;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.ThreadLocalRandom;

/**
 * Benchmark controller for the MVC + Platform Threads variant.
 *
 * All 4 benchmark endpoints are here:
 *   /api/aggregate   → I/O-bound (3 parallel HTTP calls)
 *   /api/compute     → CPU-bound (heavy hashing)
 *   /api/db-read     → DB-bound (JPA query through HikariCP)
 *   /api/stream      → SSE streaming (backpressure test)
 */
@RestController
@RequestMapping("/api")
public class BenchmarkController {

    private final DownstreamService downstreamService;
    private final ProductRepository productRepository;

    /**
     * BOUNDED platform-thread pool for the 3 parallel downstream calls.
     * Default = 3 x Tomcat max threads (150), so it never caps below what Tomcat
     * can admit, but it is still a real, finite OS-thread budget — which is the
     * defining property of the platform-thread model. (An unbounded cached pool
     * would silently turn this variant into "unbounded OS threads".)
     */
    private final ExecutorService downstreamExecutor;

    /**
     * BOUNDED pool that runs SSE producers. Default = Tomcat max threads (50).
     * Each open stream holds one OS thread for its whole lifetime: this is the
     * cost model we want to measure for platform threads.
     */
    private final ExecutorService sseExecutor;

    private final int sseDefaultEvents;
    private final long sseDefaultIntervalMs;
    private final int sseDefaultPayloadBytes;
    private final double dbSimulatedLatencySeconds;

    public BenchmarkController(DownstreamService downstreamService,
                               ProductRepository productRepository,
                               @Value("${benchmark.platform.downstream-pool-size:150}") int downstreamPoolSize,
                               @Value("${benchmark.platform.sse-pool-size:50}") int ssePoolSize,
                               @Value("${benchmark.sse.events:200}") int sseDefaultEvents,
                               @Value("${benchmark.sse.interval-ms:25}") long sseDefaultIntervalMs,
                               @Value("${benchmark.sse.payload-bytes:400}") int sseDefaultPayloadBytes,
                               @Value("${benchmark.db.simulated-latency-ms:20}") long dbSimulatedLatencyMs) {
        this.downstreamService = downstreamService;
        this.productRepository = productRepository;
        this.downstreamExecutor = Executors.newFixedThreadPool(downstreamPoolSize);
        this.sseExecutor = Executors.newFixedThreadPool(ssePoolSize);
        this.sseDefaultEvents = sseDefaultEvents;
        this.sseDefaultIntervalMs = sseDefaultIntervalMs;
        this.sseDefaultPayloadBytes = sseDefaultPayloadBytes;
        this.dbSimulatedLatencySeconds = dbSimulatedLatencyMs / 1000.0;
    }

    @PreDestroy
    void shutdownExecutors() {
        downstreamExecutor.shutdownNow();
        sseExecutor.shutdownNow();
    }

    // ─────────────────────────────────────────────
    // Scenario 1: I/O-bound (3 parallel HTTP calls)
    // ─────────────────────────────────────────────
    @GetMapping("/aggregate")
    public AggregatedResponse aggregate() {
        long start = System.currentTimeMillis();
        Thread currentThread = Thread.currentThread();

        // Run 3 downstream calls in parallel using CompletableFuture on a BOUNDED pool
        CompletableFuture<ServiceResponse> futureA =
                CompletableFuture.supplyAsync(downstreamService::callServiceA, downstreamExecutor);
        CompletableFuture<ServiceResponse> futureB =
                CompletableFuture.supplyAsync(downstreamService::callServiceB, downstreamExecutor);
        CompletableFuture<ServiceResponse> futureC =
                CompletableFuture.supplyAsync(downstreamService::callServiceC, downstreamExecutor);

        // Wait for all to complete
        CompletableFuture.allOf(futureA, futureB, futureC).join();

        List<ServiceResponse> results = List.of(
                futureA.join(),
                futureB.join(),
                futureC.join()
        );

        long elapsed = System.currentTimeMillis() - start;
        String threadInfo = "platform | " + currentThread.getName()
                + " | isVirtual=" + currentThread.isVirtual();

        return new AggregatedResponse(results, elapsed, threadInfo);
    }

    // ─────────────────────────────────────────────
    // Scenario 2: CPU-bound (heavy hashing)
    // ─────────────────────────────────────────────
    @GetMapping("/compute")
    public String compute() {
        // Simulate CPU-intensive work: 10,000 rounds of SHA-256 hashing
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
    }

    // ─────────────────────────────────────────────
    // Scenario 3: DB-bound (JPA + HikariCP)
    // Indexed range read + server-side pg_sleep: every query holds its pooled
    // connection for a deterministic time, so the CONNECTION POOL (not Postgres
    // CPU) is the bottleneck. Theoretical capacity = poolSize / latency.
    // ─────────────────────────────────────────────
    @GetMapping("/db-read")
    public List<Product> dbRead() {
        long fromId = ThreadLocalRandom.current().nextLong(1, 992);
        return productRepository.findProductRangeWithLatency(fromId, fromId + 9, dbSimulatedLatencySeconds);
    }

    // ─────────────────────────────────────────────
    // Scenario 4: SSE Streaming
    // One producer per stream on a BOUNDED platform-thread pool: each open
    // stream holds an OS thread for its entire lifetime. emitter.send() is a
    // blocking write, so a slow client blocks (i.e. back-pressures) its thread.
    // ─────────────────────────────────────────────
    @GetMapping(value = "/stream", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public SseEmitter stream(@RequestParam(required = false) Integer events,
                             @RequestParam(required = false) Long intervalMs,
                             @RequestParam(required = false) Integer payloadBytes) {
        final int n = clamp(events, sseDefaultEvents, 1, 100_000);
        final long interval = clamp(intervalMs, sseDefaultIntervalMs, 0, 10_000);
        final String padding = "X".repeat(clamp(payloadBytes, sseDefaultPayloadBytes, 0, 65_536));

        SseEmitter emitter = new SseEmitter(n * interval + 30_000L);

        sseExecutor.submit(() -> {
            try {
                for (int i = 0; i < n; i++) {
                    if (interval > 0) {
                        Thread.sleep(interval);
                    }
                    emitter.send(SseEmitter.event()
                            .id(String.valueOf(i))
                            .name("message")
                            .data("chunk-" + i + "-" + System.currentTimeMillis() + "-" + padding));
                }
                emitter.complete();
            } catch (Exception e) {
                emitter.completeWithError(e);
            }
        });

        return emitter;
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
