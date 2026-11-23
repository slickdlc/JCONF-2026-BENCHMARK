import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter, Rate } from 'k6/metrics';

const connectionErrors = new Counter('sse_connection_errors');
const successRate = new Rate('sse_success_rate');

export const options = {
  scenarios: {
    sse_clients_cloud: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '30s', target: 20 },   // Fase 1: Calentamiento
        { duration: '60s', target: 60 },   // Fase 2: Flujo sostenido de eventos
        { duration: '90s', target: 180 },  // Fase 3: 180 conexiones simultáneas de streaming de larga duración
        { duration: '30s', target: 0 },    // Fase 4: Desconexión y cooldown
      ],
    },
  },
  thresholds: {
    'sse_success_rate': ['rate>0.95'],
  },
};

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const params = {
    headers: {
      'Accept': 'text/event-stream',
      'Cache-Control': 'no-cache',
    },
    timeout: '45s',
  };

  const res = http.get(`${BASE_URL}/api/stream`, params);

  const passed = check(res, {
    'status is 200': (r) => r.status === 200,
    'content-type is event-stream': (r) =>
      r.headers['Content-Type'] && r.headers['Content-Type'].includes('text/event-stream'),
    'has received events': (r) => r.body && r.body.length > 0,
  });

  successRate.add(passed);
  if (!passed) {
    connectionErrors.add(1);
  }

  sleep(0.5);
}

