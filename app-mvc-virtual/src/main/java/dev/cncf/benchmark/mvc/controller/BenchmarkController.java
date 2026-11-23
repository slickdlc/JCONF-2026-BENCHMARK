package dev.cncf.benchmark.mvc.controller;

import dev.cncf.benchmark.mvc.dto.AggregatedResponse;
import dev.cncf.benchmark.mvc.dto.ServiceResponse;
import dev.cncf.benchmark.mvc.model.Product;
import dev.cncf.benchmark.mvc.repository.ProductRepository;
import dev.cncf.benchmark.mvc.service.DownstreamService;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;
import org.springframework.web.servlet.mvc.method.annotation.SseEmitter;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import jakarta.annotation.PreDestroy;

import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Semaphore;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.TimeUnit;

/**
 * Benchmark controller for the MVC + Virtual Threads variant (JDK 25).
 *
 * Key differences from the platform-threads version:
 *   - Fan-out runs on Executors.newVirtualThreadPerTaskExecutor(): stable, GA API.
 *     (StructuredTaskScope is still a PREVIEW API in JDK 25 and would require
 *     --enable-preview, which production services do not run with. It belongs in
 *     the slides as a "where Loom is going" code sample, not in a benchmark.)
 *   - SSE emitter runs on virtual threads (unbounded, lightweight)
 *   - No OS thread pool starvation — no fixed executor required
 *   - Optional admission BULKHEAD (Semaphore) on /api/aggregate, enabled with
 *     benchmark.virtual.bulkhead.max-concurrent > 0, to demonstrate how to stop
 *     virtual threads from stampeding a finite-capacity downstream.
 */
@RestController
@RequestMapping("/api")
public class BenchmarkController {

    private final DownstreamService downstreamService;
    private final ProductRepository productRepository;

    /** One new virtual thread per downstream call (the idiomatic Loom executor). */
    private final ExecutorService fanOutExecutor = Executors.newVirtualThreadPerTaskExecutor();

    /** null = bulkhead disabled (default, pure Loom behaviour). */
    private final Semaphore aggregateBulkhead;
    private final long bulkheadAcquireTimeoutMs;

    private final int sseDefaultEvents;
    private final long sseDefaultIntervalMs;
    private final int sseDefaultPayloadBytes;
    private final double dbSimulatedLatencySeconds;

    public BenchmarkController(DownstreamService downstreamService,
                               ProductRepository productRepository,
                               @Value("${benchmark.virtual.bulkhead.max-concurrent:0}") int bulkheadMaxConcurrent,
                               @Value("${benchmark.virtual.bulkhead.acquire-timeout-ms:1000}") long bulkheadAcquireTimeoutMs,
                               @Value("${benchmark.sse.events:200}") int sseDefaultEvents,
                               @Value("${benchmark.sse.interval-ms:25}") long sseDefaultIntervalMs,
                               @Value("${benchmark.sse.payload-bytes:400}") int sseDefaultPayloadBytes,
                               @Value("${benchmark.db.simulated-latency-ms:20}") long dbSimulatedLatencyMs) {
        this.downstreamService = downstreamService;
        this.productRepository = productRepository;
        this.aggregateBulkhead = bulkheadMaxConcurrent > 0 ? new Semaphore(bulkheadMaxConcurrent, true) : null;
        this.bulkheadAcquireTimeoutMs = bulkheadAcquireTimeoutMs;
        this.sseDefaultEvents = sseDefaultEvents;
        this.sseDefaultIntervalMs = sseDefaultIntervalMs;
        this.sseDefaultPayloadBytes = sseDefaultPayloadBytes;
        this.dbSimulatedLatencySeconds = dbSimulatedLatencyMs / 1000.0;
    }

    @PreDestroy
    void shutdownExecutor() {
        fanOutExecutor.shutdownNow();
    }

    // ─────────────────────────────────────────────
    // Scenario 1: I/O-bound (3 parallel HTTP calls)
    // Same shape as the platform variant (CompletableFuture + executor) so the
    // ONLY difference measured is the thread model: virtual vs bounded platform.
    // ─────────────────────────────────────────────
    @GetMapping("/aggregate")
    public AggregatedResponse aggregate() throws InterruptedException {
        // throws InterruptedException: Semaphore.tryAcquire below
        if (aggregateBulkhead == null) {
            return doAggregate();
        }
        // Admission control: shed load fast (503) instead of stampeding downstream.
        if (!aggregateBulkhead.tryAcquire(bulkheadAcquireTimeoutMs, TimeUnit.MILLISECONDS)) {
            throw new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "Bulkhead full");
        }
        try {
            return doAggregate();
        } finally {
            aggregateBulkhead.release();
        }
    }

    private AggregatedResponse doAggregate() {
        long start = System.currentTimeMillis();
        Thread currentThread = Thread.currentThread();

        CompletableFuture<ServiceResponse> futureA =
                CompletableFuture.supplyAsync(downstreamService::callServiceA, fanOutExecutor);
        CompletableFuture<ServiceResponse> futureB =
                CompletableFuture.supplyAsync(downstreamService::callServiceB, fanOutExecutor);
        CompletableFuture<ServiceResponse> futureC =
                CompletableFuture.supplyAsync(downstreamService::callServiceC, fanOutExecutor);

        // Identical join semantics to the platform variant (fairness). Each call is
        // bounded by the HTTP client's read timeout.
        CompletableFuture.allOf(futureA, futureB, futureC).join();

        List<ServiceResponse> results = List.of(futureA.join(), futureB.join(), futureC.join());
        long elapsed = System.currentTimeMillis() - start;
        String threadInfo = "virtual | " + currentThread.getName()
                + " | isVirtual=" + currentThread.isVirtual();

        return new AggregatedResponse(results, elapsed, threadInfo);
    }

    // ─────────────────────────────────────────────
    // Scenario 2: CPU-bound (heavy hashing)
    // ─────────────────────────────────────────────
    @GetMapping("/compute")
    public String compute() {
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
    // Indexed range read + server-side pg_sleep: the CONNECTION POOL is the
    // bottleneck (capacity = poolSize / latency), not Postgres CPU.
    // ─────────────────────────────────────────────
    @GetMapping("/db-read")
    public List<Product> dbRead() {
        long fromId = ThreadLocalRandom.current().nextLong(1, 992);
        return productRepository.findProductRangeWithLatency(fromId, fromId + 9, dbSimulatedLatencySeconds);
    }

    // ─────────────────────────────────────────────
    // Scenario 4: SSE Streaming
    // One virtual thread per stream — no pool needed.
    // NOTE: emitter.send() is a BLOCKING write on the servlet output stream:
    // with a slow client the producer virtual thread simply parks (implicit
    // back-pressure, cheap on Loom). What MVC lacks is a *declarative* demand
    // signal (request(n)) and operators to drop/buffer/sample.
    // ─────────────────────────────────────────────
    @GetMapping(value = "/stream", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public SseEmitter stream(@RequestParam(required = false) Integer events,
                             @RequestParam(required = false) Long intervalMs,
                             @RequestParam(required = false) Integer payloadBytes) {
        final int n = clamp(events, sseDefaultEvents, 1, 100_000);
        final long interval = clamp(intervalMs, sseDefaultIntervalMs, 0, 10_000);
        final String padding = "X".repeat(clamp(payloadBytes, sseDefaultPayloadBytes, 0, 65_536));

        SseEmitter emitter = new SseEmitter(n * interval + 30_000L);

        Thread.ofVirtual().name("sse-producer").start(() -> {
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
