// ==============================================================================
// Scenario 0: DOWNSTREAM VALIDATION (run BEFORE any I/O benchmark).
// Hits WireMock directly (no Spring app involved) with the same traffic mix
// that /api/aggregate generates: 1/3 service-a (100 ms), 1/3 service-b (200 ms),
// 1/3 service-c (300 ms).
//
// The I/O scenario at N rps sends 3N rps downstream. The runner passes
// STEPS up to 3 x (highest io-bound step it is about to run). PASS criteria per
// step (see analyze_results.py --validate-downstream):
//   - error rate == 0, no dropped iterations
//   - p99 <= nominal delay + 50 ms  (i.e. WireMock adds no queueing)
// The highest clean step (MAX_CLEAN_RATE) caps the io-bound steps: above it the
// I/O results would measure WireMock, not Spring.
// ==============================================================================
import http from 'k6/http';
import { check } from 'k6';
import { Trend } from 'k6/metrics';
import { buildSteppedOptions, stepsFor, writeSummary } from './lib.js';

// Overhead = observed latency - configured fixedDelay (should be ~0-10 ms).
const overhead = new Trend('downstream_overhead_ms', true);

export const options = buildSteppedOptions({
  steps: stepsFor('downstream-validation'),
  stepDuration: '30s',
  warmupRate: 150,
  warmupDuration: '15s',
  expectedLatencyS: 0.25,
  maxVUsCap: 3000,
  extraTrendMetrics: ['downstream_overhead_ms'],
});

const BASE_URL = __ENV.TARGET_URL || 'http://wiremock:8080';
const SERVICES = [
  { path: '/service-a', delay: 100 },
  { path: '/service-b', delay: 200 },
  { path: '/service-c', delay: 300 },
];

export default function () {
  const svc = SERVICES[(__ITER + __VU) % 3];
  const res = http.get(`${BASE_URL}${svc.path}`, { timeout: '5s' });
  if (res.status === 200) {
    overhead.add(res.timings.duration - svc.delay);
  }
  check(res, { 'status is 200': (r) => r.status === 200 });
}

export function handleSummary(data) {
  return writeSummary(data, 'downstream-validation');
}
