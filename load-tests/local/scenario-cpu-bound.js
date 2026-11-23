import http from 'k6/http';
import { check, sleep } from 'k6';
import { Trend, Counter } from 'k6/metrics';

const responseTime = new Trend('response_time_ms');
const errorCount = new Counter('errors');

export const options = {
  scenarios: {
    cpu_stress: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '10s', target: 5 },
        { duration: '15s', target: 15 },
        { duration: '15s', target: 30 },
        { duration: '5s',  target: 0 },
      ],
    },
  },
  thresholds: {
    'http_req_duration': ['p(95)<3000'],
  },
};

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const res = http.get(`${BASE_URL}/api/compute`, {
    timeout: '10s',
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
