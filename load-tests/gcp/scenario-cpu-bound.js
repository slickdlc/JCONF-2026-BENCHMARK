import http from 'k6/http';
import { check, sleep } from 'k6';
import { Trend, Counter } from 'k6/metrics';

const responseTime = new Trend('response_time_ms');
const errorCount = new Counter('errors');

export const options = {
  scenarios: {
    cpu_stress_cloud: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '30s', target: 10 },  // Fase 1: Calentamiento JIT
        { duration: '60s', target: 30 },  // Fase 2: Carga sostenida (100% de 1-2 cores)
        { duration: '60s', target: 60 },  // Fase 3: Saturación completa de los 2 vCPUs dedicados
        { duration: '30s', target: 0 },   // Fase 4: Cooldown
      ],
    },
  },
  thresholds: {
    'http_req_duration': ['p(95)<4000'],
  },
};

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const res = http.get(`${BASE_URL}/api/compute`, {
    timeout: '15s',
  });

  responseTime.add(res.timings.duration);

  const passed = check(res, {
    'status is 200': (r) => r.status === 200,
    'hash received': (r) => r.body && r.body.length === 64, // SHA-256 hex string
  });

  if (!passed) {
    errorCount.add(1);
  }

  sleep(0.02);
}

