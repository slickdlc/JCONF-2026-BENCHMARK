// ==============================================================================
// Scenario 3: DB connection pool (/api/db-read).
// Each query = indexed PK range read + pg_sleep(DB_SIMULATED_LATENCY_MS=20 ms),
// so a connection is held ~20 ms while Postgres burns ~0 CPU.
//
// Theoretical capacity (pool = 10 for Hikari AND R2DBC):
//   10 connections / 0.020 s = 500 rps (minus small overhead)
// Above that, requests queue in the pool (Hikari getConnection / R2DBC acquire)
// until connection-timeout = 5 s, then fail. That is the "funnel effect".
// ==============================================================================
import http from 'k6/http';
import { check } from 'k6';
import { buildSteppedOptions, writeSummary } from './lib.js';

export const options = buildSteppedOptions({
  steps: [100, 200, 300, 400, 500, 600, 800],
  stepDuration: '45s',
  warmupRate: 50,
  warmupDuration: '30s',
  expectedLatencyS: 0.05,
  maxVUsCap: 1500,
});

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const res = http.get(`${BASE_URL}/api/db-read`, {
    headers: { Accept: 'application/json' },
    timeout: '10s',
  });

  check(res, {
    'status is 200': (r) => r.status === 200,
    'got 10 products': (r) => {
      if (r.status !== 200) return false;
      try {
        const list = JSON.parse(r.body);
        return Array.isArray(list) && list.length === 10;
      } catch (e) {
        return false;
      }
    },
  });
}

export function handleSummary(data) {
  return writeSummary(data, 'db-pool');
}

