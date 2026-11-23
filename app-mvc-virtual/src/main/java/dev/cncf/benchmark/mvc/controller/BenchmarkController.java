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
import java.util.List;
import java.util.concurrent.Semaphore;
import java.util.concurrent.StructuredTaskScope;
import java.util.concurrent.ThreadLocalRandom;
import java.util.concurrent.TimeUnit;

/**
 * Benchmark controller for the MVC + Virtual Threads variant.
 *
 * Key differences from the platform-threads version:
 *   - Uses Structured Concurrency (StructuredTaskScope, JEP 480) for I/O-bound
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

    // ─────────────────────────────────────────────
    // Scenario 1: I/O-bound (3 parallel HTTP calls)
    // Uses StructuredTaskScope.ShutdownOnFailure for structured concurrency:
    //   - All subtasks run on virtual threads automatically
    //   - If any subtask fails, the remaining are cancelled
    //   - Clean stack traces and automatic lifecycle management
    // ─────────────────────────────────────────────
    @GetMapping("/aggregate")
    public AggregatedResponse aggregate() throws InterruptedException {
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

    private AggregatedResponse doAggregate() throws InterruptedException {
        long start = System.currentTimeMillis();
        Thread currentThread = Thread.currentThread();

        try (var scope = new StructuredTaskScope.ShutdownOnFailure()) {
            var futureA = scope.fork(downstreamService::callServiceA);
            var futureB = scope.fork(downstreamService::callServiceB);
            var futureC = scope.fork(downstreamService::callServiceC);

            scope.join();           // Wait for all subtasks
            scope.throwIfFailed();  // Propagate any failure

            List<ServiceResponse> results = List.of(
                    futureA.get(),
                    futureB.get(),
                    futureC.get()
            );

            long elapsed = System.currentTimeMillis() - start;
            String threadInfo = "virtual+structured | " + currentThread.getName()
                    + " | isVirtual=" + currentThread.isVirtual();

            return new AggregatedResponse(results, elapsed, threadInfo);
        } catch (java.util.concurrent.ExecutionException e) {
            throw new RuntimeException("Downstream call failed", e.getCause());
        }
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
