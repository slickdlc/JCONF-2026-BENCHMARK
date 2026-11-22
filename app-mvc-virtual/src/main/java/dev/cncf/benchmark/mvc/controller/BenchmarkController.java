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
 * Benchmark controller for the MVC + Virtual Threads variant.
 *
 * Key differences from the platform-threads version:
 *   - Uses Virtual Thread per task executor (Java 21 GA Loom)
 *   - SSE emitter runs on virtual threads (unbounded, lightweight)
 *   - No OS thread pool starvation
 */
@RestController
@RequestMapping("/api")
public class BenchmarkController {

    private final DownstreamService downstreamService;
    private final ProductRepository productRepository;
    private final ExecutorService virtualExecutor = Executors.newVirtualThreadPerTaskExecutor();

    public BenchmarkController(DownstreamService downstreamService,
                               ProductRepository productRepository) {
        this.downstreamService = downstreamService;
        this.productRepository = productRepository;
    }

    // ─────────────────────────────────────────────
    // Scenario 1: I/O-bound (3 parallel HTTP calls)
    // Runs on virtual threads without thread pool limits
    // ─────────────────────────────────────────────
    @GetMapping("/aggregate")
    public AggregatedResponse aggregate() {
        long start = System.currentTimeMillis();
        Thread currentThread = Thread.currentThread();

        CompletableFuture<ServiceResponse> futureA =
                CompletableFuture.supplyAsync(downstreamService::callServiceA, virtualExecutor);
        CompletableFuture<ServiceResponse> futureB =
                CompletableFuture.supplyAsync(downstreamService::callServiceB, virtualExecutor);
        CompletableFuture<ServiceResponse> futureC =
                CompletableFuture.supplyAsync(downstreamService::callServiceC, virtualExecutor);

        CompletableFuture.allOf(futureA, futureB, futureC).join();

        List<ServiceResponse> results = List.of(
                futureA.join(),
                futureB.join(),
                futureC.join()
        );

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
    // ─────────────────────────────────────────────
    @GetMapping("/db-read")
    public List<Product> dbRead() {
        return productRepository.findRandomProducts();
    }

    // ─────────────────────────────────────────────
    // Scenario 4: SSE Streaming (backpressure test)
    // Uses a virtual thread directly — no pool needed
    // ─────────────────────────────────────────────
    @GetMapping(value = "/stream", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public SseEmitter stream() {
        SseEmitter emitter = new SseEmitter(60_000L);

        // Virtual thread: lightweight, no pool management
        Thread.ofVirtual().name("sse-producer").start(() -> {
            try {
                for (int i = 0; i < 500; i++) {
                    emitter.send(SseEmitter.event()
                            .id(String.valueOf(i))
                            .name("message")
                            .data("chunk-" + i + "-" + System.currentTimeMillis()));
                    Thread.sleep(10);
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
