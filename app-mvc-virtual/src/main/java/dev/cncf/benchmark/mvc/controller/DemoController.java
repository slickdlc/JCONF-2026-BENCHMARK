package dev.cncf.benchmark.mvc.controller;

import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.locks.ReentrantLock;

/**
 * Live conference demos (JDK 25). NOT part of the measured benchmark.
 *
 * 1. /api/demo/pinning     — JEP 491 (JDK 24+): blocking inside synchronized no
 *                            longer pins the carrier. Compare with the
 *                            jvm.threads.virtual.pinned metric / JFR jdk.VirtualThreadPinned.
 * 2. /api/demo/threadlocal — per-thread memory cost of ThreadLocal at Loom scale.
 * 3. /api/demo/scopedvalue — ScopedValue (JEP 506, FINAL in JDK 25), the replacement.
 */
@RestController
@RequestMapping("/api/demo")
public class DemoController {

    private static final ThreadLocal<byte[]> MEMORY_HOG = new ThreadLocal<>();
    private static final ScopedValue<String> REQUEST_USER = ScopedValue.newInstance();

    /**
     * Starts N virtual threads; each one blocks (sleep) while holding ITS OWN lock.
     * Locks are independent, so the ideal wall time is ~sleepMs regardless of N.
     *
     *  - mode=synchronized : on JDK <= 23 each sleeping thread pinned its carrier, so
     *    wall time grew to ~ceil(N / carriers) x sleepMs. On JDK 25 (JEP 491) it is ~sleepMs.
     *  - mode=reentrantlock: never pinned (baseline to compare against).
     *
     * pinningExpected=false on this JDK; the response shows the measured evidence.
     */
    @GetMapping("/pinning")
    public Map<String, Object> pinning(@RequestParam(defaultValue = "synchronized") String mode,
                                       @RequestParam(defaultValue = "64") int threads,
                                       @RequestParam(defaultValue = "100") long sleepMs) throws Exception {
        int n = Math.max(1, Math.min(threads, 10_000));
        long sleep = Math.max(1, Math.min(sleepMs, 5_000));
        long start = System.nanoTime();

        try (ExecutorService vts = Executors.newVirtualThreadPerTaskExecutor()) {
            List<Future<?>> futures = new ArrayList<>(n);
            for (int i = 0; i < n; i++) {
                if ("reentrantlock".equalsIgnoreCase(mode)) {
                    ReentrantLock lock = new ReentrantLock();
                    futures.add(vts.submit(() -> {
                        lock.lock();
                        try {
                            Thread.sleep(sleep);
                        } finally {
                            lock.unlock();
                        }
                        return null;
                    }));
                } else {
                    Object monitor = new Object();
                    futures.add(vts.submit(() -> {
                        synchronized (monitor) {
                            Thread.sleep(sleep); // pinned carrier on JDK <= 23, not on JDK 25
                        }
                        return null;
                    }));
                }
            }
            for (Future<?> f : futures) {
                f.get();
            }
        }

        long wallMs = (System.nanoTime() - start) / 1_000_000;
        int carriers = Integer.getInteger("jdk.virtualThreadScheduler.parallelism",
                Runtime.getRuntime().availableProcessors());
        long pinnedWorstCaseMs = (long) Math.ceil((double) n / carriers) * sleep;
        return Map.of(
                "jdk", Runtime.version().toString(),
                "mode", mode,
                "virtualThreads", n,
                "carrierThreads", carriers,
                "sleepMs", sleep,
                "wallMs", wallMs,
                "wallMsIfPinned", pinnedWorstCaseMs,
                "verdict", wallMs < pinnedWorstCaseMs / 2 ? "NOT pinned (JEP 491)" : "PINNED"
        );
    }

    /**
     * Demonstrates ThreadLocal overhead: each virtual thread that touches this
     * endpoint retains kbSize KB until it ends. At Loom scale (100k threads) a
     * 1 MB ThreadLocal is 100 GB. Prefer ScopedValue (see /scopedvalue).
     */
    @GetMapping("/threadlocal")
    public Map<String, Object> threadLocal(@RequestParam(defaultValue = "1024") int kbSize) {
        int kb = Math.max(1, Math.min(kbSize, 16_384));
        MEMORY_HOG.set(new byte[kb * 1024]);
        try {
            Thread current = Thread.currentThread();
            return Map.of(
                    "action", "threadlocal_allocation",
                    "allocatedKb", kb,
                    "thread", current.toString(),
                    "recommendation", "Use ScopedValue (final in JDK 25, JEP 506): immutable, bounded lifetime"
            );
        } finally {
            MEMORY_HOG.remove();
        }
    }

    /**
     * ScopedValue (JEP 506, final in JDK 25): an immutable value bound for the
     * dynamic extent of a call; automatically gone when the scope ends and
     * cheap to share with child virtual threads.
     */
    @GetMapping("/scopedvalue")
    public Map<String, Object> scopedValue(@RequestParam(defaultValue = "alice") String user) throws Exception {
        String seen = ScopedValue.where(REQUEST_USER, user).call(this::deepServiceCall);
        return Map.of(
                "boundUser", user,
                "seenDeepInCallStack", seen,
                "boundAfterScope", REQUEST_USER.isBound()
        );
    }

    private String deepServiceCall() {
        return REQUEST_USER.get();
    }
}
