import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter, Rate } from 'k6/metrics';

const connectionErrors = new Counter('sse_connection_errors');
const successRate = new Rate('sse_success_rate');

export const options = {
  scenarios: {
    sse_clients: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: '10s', target: 5 },
        { duration: '15s', target: 15 },
        { duration: '15s', target: 40 },
        { duration: '5s',  target: 0 },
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
    timeout: '30s',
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
