import http from 'k6/http';
import { check, sleep } from 'k6';
import { Trend, Counter } from 'k6/metrics';

const responseTime = new Trend('response_time_ms');
const errorCount = new Counter('errors');

export const options = {
  scenarios: {
    ramp_up: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '10s', target: 10 },    // Calentamiento
        { duration: '15s', target: 30 },    // Normal (bajo el límite de 50 threads de Tomcat)
        { duration: '20s', target: 80 },    // Saturación (supera los 50 threads de Tomcat)
        { duration: '5s',  target: 0 },     // Cooldown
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

  // Small pacing to avoid local socket exhaustion
  sleep(0.05);
}
