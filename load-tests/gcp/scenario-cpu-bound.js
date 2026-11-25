// ==============================================================================
// Scenario 2: CPU-bound (/api/compute -> 10,000 x SHA-256).
// The SUT has exactly 2 vCPUs (Guaranteed QoS + -XX:ActiveProcessorCount=2).
// Run 20261124-090229 (c4 nodes, SHA-NI): ~0.8 ms CPU/request, only ~0.47 cores at
// 600 rps -> the CPU never saturated. Steps (load-tests/gcp/steps.json) now go up to
// 3000 rps to locate the knee (~2500 rps expected) and observe how each model
// degrades once CPU is exhausted (queueing vs errors).
// ==============================================================================
import http from 'k6/http';
import { check } from 'k6';
import { buildSteppedOptions, stepsFor, writeSummary } from './lib.js';

export const options = buildSteppedOptions({
  steps: stepsFor('cpu-bound'),
  stepDuration: '45s',
  warmupRate: 100,
  warmupDuration: '30s',
  expectedLatencyS: 0.05,
  maxVUsCap: 1000,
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

