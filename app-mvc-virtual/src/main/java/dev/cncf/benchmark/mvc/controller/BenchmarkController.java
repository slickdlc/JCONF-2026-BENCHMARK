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
import java.util.concurrent.StructuredTaskScope;

/**
 * Benchmark controller for the MVC + Virtual Threads variant.
 *
 * Key differences from the platform-threads version:
 *   - Uses Structured Concurrency (StructuredTaskScope, JEP 480) for I/O-bound
 *   - SSE emitter runs on virtual threads (unbounded, lightweight)
 *   - No OS thread pool starvation — no fixed executor required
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
    // Uses StructuredTaskScope.ShutdownOnFailure for structured concurrency:
    //   - All subtasks run on virtual threads automatically
    //   - If any subtask fails, the remaining are cancelled
    //   - Clean stack traces and automatic lifecycle management
    // ─────────────────────────────────────────────
    @GetMapping("/aggregate")
    public AggregatedResponse aggregate() throws InterruptedException {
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
    // ─────────────────────────────────────────────
    @GetMapping("/db-read")
    public List<Product> dbRead() {
        return productRepository.findRandomProducts();
    }

    // ─────────────────────────────────────────────
    // Scenario 4: SSE Streaming (backpressure test)
    // Uses a virtual thread directly — no pool needed.
    // NOTE: SseEmitter is purely push-based with NO backpressure.
    // If clients are slow, data accumulates in JVM heap buffers.
    // Events are emitted at ~1ms intervals (1000 events) to stress the
    // push model and reveal the lack of demand-driven flow control.
    // ─────────────────────────────────────────────
    @GetMapping(value = "/stream", produces = MediaType.TEXT_EVENT_STREAM_VALUE)
    public SseEmitter stream() {
        SseEmitter emitter = new SseEmitter(60_000L);

        // Virtual thread: lightweight, no pool management
        Thread.ofVirtual().name("sse-producer").start(() -> {
            try {
                for (int i = 0; i < 1000; i++) {
                    // Build a payload with realistic size (~512 bytes) to stress buffers
                    String payload = "chunk-" + i + "-" + System.currentTimeMillis()
                            + "-" + "X".repeat(400);
                    emitter.send(SseEmitter.event()
                            .id(String.valueOf(i))
                            .name("message")
                            .data(payload));
                    Thread.sleep(1);  // 1ms interval — fast enough to stress push model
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
