package dev.cncf.benchmark.mvc.controller;

import dev.cncf.benchmark.mvc.dto.AggregatedResponse;
import dev.cncf.benchmark.mvc.dto.ServiceResponse;
import dev.cncf.benchmark.mvc.model.Product;
import dev.cncf.benchmark.mvc.repository.ProductRepository;
import dev.cncf.benchmark.mvc.service.DownstreamService;
import org.springframework.http.MediaType;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.servlet.mvc.method.annotation.SseEmitter;

import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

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
     * Cached thread pool for parallel downstream calls.
     * Unlike the previous fixed(50) pool which consumed 2 threads per request
     * (1 Tomcat + 1 executor), a cached pool grows/shrinks on demand and avoids
     * artificially capping I/O parallelism below Tomcat's own thread limit.
     * In production, consider a bounded pool sized to downstream capacity.
     */
    private final ExecutorService parallelExecutor = Executors.newCachedThreadPool();

    public BenchmarkController(DownstreamService downstreamService,
                               ProductRepository productRepository) {
        this.downstreamService = downstreamService;
        this.productRepository = productRepository;
    }

    // ─────────────────────────────────────────────
    // Scenario 1: I/O-bound (3 parallel HTTP calls)
    // ─────────────────────────────────────────────
    @GetMapping("/aggregate")
    public AggregatedResponse aggregate() {
        long start = System.currentTimeMillis();
        Thread currentThread = Thread.currentThread();

        // Run 3 downstream calls in parallel using CompletableFuture
        CompletableFuture<ServiceResponse> futureA =
                CompletableFuture.supplyAsync(downstreamService::callServiceA, parallelExecutor);
        CompletableFuture<ServiceResponse> futureB =
                CompletableFuture.supplyAsync(downstreamService::callServiceB, parallelExecutor);
        CompletableFuture<ServiceResponse> futureC =
                CompletableFuture.supplyAsync(downstreamService::callServiceC, parallelExecutor);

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
    // ─────────────────────────────────────────────
    @GetMapping("/db-read")
    public List<Product> dbRead() {
        return productRepository.findRandomProducts();
    }

    // ─────────────────────────────────────────────
    // Scenario 4: SSE Streaming (backpressure test)
    // SseEmitter is purely push-based with NO backpressure.
    // Events at 1ms intervals with ~512B payloads stress the push model.
    // ─────────────────────────────────────────────
    @GetMapping(value = "/stream", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public SseEmitter stream() {
        SseEmitter emitter = new SseEmitter(60_000L); // 60s timeout

        parallelExecutor.submit(() -> {
            try {
                for (int i = 0; i < 1000; i++) {
                    String payload = "chunk-" + i + "-" + System.currentTimeMillis()
                            + "-" + "X".repeat(400);
                    emitter.send(SseEmitter.event()
                            .id(String.valueOf(i))
                            .name("message")
                            .data(payload));
                    Thread.sleep(1); // 1ms — fast enough to stress push model
                }
                emitter.complete();
            } catch (Exception e) {
                emitter.completeWithError(e);
            }
        });

        return emitter;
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
