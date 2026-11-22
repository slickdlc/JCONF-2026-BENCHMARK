package dev.cncf.benchmark.mvc.dto;

/**
 * Response from a single downstream service call.
 */
public record ServiceResponse(String source, String data) {
}
