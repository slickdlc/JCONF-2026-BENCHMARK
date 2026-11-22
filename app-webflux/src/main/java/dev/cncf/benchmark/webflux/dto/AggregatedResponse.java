package dev.cncf.benchmark.webflux.dto;

import java.util.List;

/**
 * Aggregated response combining data from multiple downstream services.
 */
public record AggregatedResponse(
        List<ServiceResponse> services,
        long totalTimeMs,
        String threadInfo
) {
}
