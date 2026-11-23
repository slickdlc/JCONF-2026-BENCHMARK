import http from 'k6/http';
import { check, sleep } from 'k6';
import { Trend, Counter } from 'k6/metrics';

const responseTime = new Trend('response_time_ms');
const errorCount = new Counter('errors');

export const options = {
  scenarios: {
    io_bound_cloud: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '30s', target: 20 },   // Fase 1: Calentamiento JIT compilador C2
        { duration: '60s', target: 80 },   // Fase 2: Carga sostenida en estado estacionario (steady-state)
        { duration: '90s', target: 200 },  // Fase 3: Saturación extrema (200 VUs x 3 calls = 600 req/s downstream)
        { duration: '30s', target: 0 },    // Fase 4: Cooldown y estabilización de GC
      ],
    },
  },
  thresholds: {
    'http_req_duration': ['p(95)<3000'],
  },
};

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const res = http.get(`${BASE_URL}/api/aggregate`, {
    headers: { 'Accept': 'application/json' },
    timeout: '10s',
  });

  responseTime.add(res.timings.duration);

  const passed = check(res, {
    'status is 200': (r) => r.status === 200,
    'has valid response': (r) => {
      try {
        const body = JSON.parse(r.body);
        return body && body.services && body.services.length === 3;
      } catch (e) {
        return false;
      }
    },
  });

  if (!passed) {
    errorCount.add(1);
  }

  // Pequeño jitter para emular distribución real de clientes
  sleep(0.05);
}

