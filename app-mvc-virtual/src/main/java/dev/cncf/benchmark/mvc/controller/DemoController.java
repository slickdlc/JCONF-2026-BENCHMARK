package dev.cncf.benchmark.mvc.controller;

import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/**
 * Controller for live conference demos:
 * 1. Pinning demonstration (synchronized block holding carrier thread)
 * 2. ThreadLocal memory consumption in massive virtual thread workloads
 */
@RestController
@RequestMapping("/api/demo")
public class DemoController {

    private final Object monitor = new Object();
    private static final ThreadLocal<byte[]> memoryHog = new ThreadLocal<>();

    /**
     * Demonstrates Thread Pinning:
     * In JDK 21, executing blocking sleep or I/O inside a synchronized block pins
     * the virtual thread to its underlying carrier thread (ForkJoinPool worker),
     * preventing other virtual threads from using it.
     * In JDK 24+ (JEP 491), synchronized methods no longer pin virtual threads!
     */
    @GetMapping("/pinning")
    public Map<String, Object> simulatePinning(@RequestParam(defaultValue = "100") long sleepMs) {
        long start = System.currentTimeMillis();
        Thread current = Thread.currentThread();

        synchronized (monitor) {
            try {
                // Sleep inside synchronized block pins carrier thread in JDK <= 23
                Thread.sleep(sleepMs);
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
            }
        }

        long elapsed = System.currentTimeMillis() - start;
        return Map.of(
                "action", "synchronized_sleep",
                "sleptMs", elapsed,
                "threadName", current.toString(),
                "isVirtual", current.isVirtual(),
                "pinnedNotice", "If run on JDK <= 23, check -Djdk.tracePinnedThreads=full in logs"
        );
    }

    /**
     * Demonstrates ThreadLocal overhead with thousands of virtual threads.
     * Storing large context in ThreadLocal multiplied by 100k virtual threads leads to memory bloat.
     */
    @GetMapping("/threadlocal")
    public Map<String, Object> simulateThreadLocal(@RequestParam(defaultValue = "1024") int kbSize) {
        // Allocate KB buffer in ThreadLocal
        memoryHog.set(new byte[kbSize * 1024]);
        Thread current = Thread.currentThread();

        return Map.of(
                "action", "threadlocal_allocation",
                "allocatedKb", kbSize,
                "thread", current.toString(),
                "recommendation", "In modern Java, migrate from ThreadLocal to ScopedValue (JEP 446/481)"
        );
    }
}
