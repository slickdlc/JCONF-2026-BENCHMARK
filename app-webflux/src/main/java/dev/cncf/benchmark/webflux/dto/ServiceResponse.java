package dev.cncf.benchmark.webflux.dto;

/**
 * Response from a single downstream service call.
 */
public record ServiceResponse(String source, String data) {
}
