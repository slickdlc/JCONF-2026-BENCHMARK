// ==============================================================================
// Scenario 2: CPU-bound (/api/compute -> 10,000 x SHA-256).
// The SUT has exactly 2 vCPUs (Guaranteed QoS + -XX:ActiveProcessorCount=2).
// Previous run saturated at ~420-480 rps; steps go beyond that to locate the knee
// and observe how each model degrades once CPU is exhausted (queueing vs errors).
// ==============================================================================
import http from 'k6/http';
import { check } from 'k6';
import { buildSteppedOptions, writeSummary } from './lib.js';

export const options = buildSteppedOptions({
  steps: [100, 200, 300, 400, 500, 600],
  stepDuration: '45s',
  warmupRate: 100,
  warmupDuration: '30s',
  expectedLatencyS: 0.05,
  maxVUsCap: 400,
});

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const res = http.get(`${BASE_URL}/api/compute`, { timeout: '10s' });

  check(res, {
    'status is 200': (r) => r.status === 200,
    'hash received': (r) => r.status === 200 && r.body && r.body.length === 64,
  });
}

export function handleSummary(data) {
  return writeSummary(data, 'cpu-bound');
}

