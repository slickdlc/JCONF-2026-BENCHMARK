import http from 'k6/http';
import { check, sleep } from 'k6';
import { Trend, Counter } from 'k6/metrics';

const responseTime = new Trend('response_time_ms');
const errorCount = new Counter('errors');

export const options = {
  scenarios: {
    db_pool_cloud: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '30s', target: 15 },   // Fase 1: Calentamiento JIT
        { duration: '60s', target: 50 },   // Fase 2: Carga sostenida por encima del pool (pool=20)
        { duration: '90s', target: 150 },  // Fase 3: Efecto embudo severo (150 VUs compitiendo por 20 conexiones)
        { duration: '30s', target: 0 },    // Fase 4: Cooldown
      ],
    },
  },
  thresholds: {
    'http_req_duration': ['p(95)<5000'],
  },
};

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const res = http.get(`${BASE_URL}/api/db-read`, {
    headers: { 'Accept': 'application/json' },
    timeout: '15s',
  });

  responseTime.add(res.timings.duration);

  const passed = check(res, {
    'status is 200': (r) => r.status === 200,
    'got products': (r) => {
      try {
        const list = JSON.parse(r.body);
        return Array.isArray(list) && list.length > 0;
      } catch (e) {
        return false;
      }
    },
  });

  if (!passed) {
    errorCount.add(1);
  }

  sleep(0.05);
}

