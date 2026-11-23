// ==============================================================================
// Scenario 1: I/O-bound fan-out (/api/aggregate -> 3 parallel downstream calls,
// 100/200/300 ms). Ideal latency ~300 ms.
//
// Expected capacity (theory, to compare against results):
//   mvc-platform : Tomcat 50 threads / 0.3 s  ~= 166 rps, then queueing
//   mvc-virtual  : bounded only by downstream / CPU
//   webflux      : bounded only by downstream / CPU
// Downstream receives 3x the offered rate (e.g. 600 rps -> 1800 rps on WireMock):
// ALWAYS run scripts/validate-downstream.* first to prove WireMock is not the bottleneck.
// ==============================================================================
import http from 'k6/http';
import { check } from 'k6';
import { buildSteppedOptions, writeSummary } from './lib.js';

export const options = buildSteppedOptions({
  steps: [50, 100, 150, 200, 300, 400, 600],
  stepDuration: '45s',
  warmupRate: 30,
  warmupDuration: '30s',
  expectedLatencyS: 0.35,
  maxVUsCap: 1500,
});

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const res = http.get(`${BASE_URL}/api/aggregate`, {
    headers: { Accept: 'application/json' },
    timeout: '10s',
  });

  check(res, {
    'status is 200': (r) => r.status === 200,
    'has 3 services': (r) => {
      if (r.status !== 200) return false;
      try {
        const body = JSON.parse(r.body);
        return Array.isArray(body.services) && body.services.length === 3;
      } catch (e) {
        return false;
      }
    },
  });
}

export function handleSummary(data) {
  return writeSummary(data, 'io-bound');
}

