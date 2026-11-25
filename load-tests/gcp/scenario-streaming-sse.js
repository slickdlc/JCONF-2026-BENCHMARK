// ==============================================================================
// Scenario 4: Long-lived SSE streams (/api/stream).
// Each stream = SSE_EVENTS (200) events every SSE_INTERVAL_MS (25 ms) => ~5 s.
// The OPEN model offers N NEW streams/s, so concurrent open streams ~= N x 5 s:
//   step 5 -> ~25 streams ... step 200 -> ~1000 concurrent streams.
// (Upper steps are bounded by k6 VU memory: each VU buffers the whole ~90 KB body.)
//
// Expected:
//   mvc-platform : producer pool = 50 OS threads -> ~50 concurrent streams
//                  (~10 new streams/s); beyond that streams WAIT for a thread,
//                  so total stream duration grows (queueing for a producer).
//   mvc-virtual / webflux : no thread cap -> duration stays ~5 s until CPU/memory.
//
// KEY METRICS (latency of a stream is NOT a useful metric by itself):
//   sse_stream_duration_ms  : should stay ~ events x interval (PRIMARY metric)
//   sse_ttfb_ms             : time to first byte. CAUTION: MVC flushes headers
//                             before the first event, WebFlux with it -> not
//                             strictly comparable across stacks; use as a trend.
//   sse_events_received     : must equal SSE_EVENTS (no silent drops)
//   sse_complete_stream     : rate of streams that delivered every event
//
// LIMITATION: k6 reads the body as fast as the network allows (fast client).
// This scenario measures CONCURRENT-STREAM CAPACITY, not slow-consumer
// back-pressure. A slow-consumer test needs a client that throttles reads.
// ==============================================================================
import http from 'k6/http';
import { check } from 'k6';
import { Trend, Rate } from 'k6/metrics';
import { buildSteppedOptions, stepsFor, writeSummary } from './lib.js';

const EVENTS = parseInt(__ENV.SSE_EVENTS || '200', 10);
const INTERVAL_MS = parseInt(__ENV.SSE_INTERVAL_MS || '25', 10);
const NOMINAL_S = (EVENTS * INTERVAL_MS) / 1000;

const streamDuration = new Trend('sse_stream_duration_ms', true);
const ttfb = new Trend('sse_ttfb_ms', true);
const eventsReceived = new Trend('sse_events_received');
const completeStream = new Rate('sse_complete_stream');

export const options = buildSteppedOptions({
  steps: stepsFor('streaming-sse'),
  stepDuration: '45s',
  warmupRate: 5,
  warmupDuration: '20s',
  expectedLatencyS: NOMINAL_S + 1,
  maxVUsCap: 2000,
  gracefulStop: '60s',
  extraTrendMetrics: ['sse_stream_duration_ms', 'sse_ttfb_ms', 'sse_events_received'],
  extraRateMetrics: ['sse_complete_stream'],
});

const BASE_URL = __ENV.TARGET_URL || 'http://localhost:8081';

export default function () {
  const res = http.get(
    `${BASE_URL}/api/stream?events=${EVENTS}&intervalMs=${INTERVAL_MS}`,
    {
      headers: { Accept: 'text/event-stream', 'Cache-Control': 'no-cache' },
      timeout: `${Math.ceil(NOMINAL_S * 6 + 30)}s`,
    }
  );

  // Both Spring MVC (SseEmitter) and WebFlux emit "event:message" lines.
  const received = res.body ? (res.body.match(/^event:\s?message$/gm) || []).length : 0;
  const complete = res.status === 200 && received === EVENTS;

  streamDuration.add(res.timings.duration);
  ttfb.add(res.timings.waiting);
  eventsReceived.add(received);
  completeStream.add(complete);

  check(res, {
    'status is 200': (r) => r.status === 200,
    'content-type is event-stream': (r) =>
      !!r.headers['Content-Type'] && r.headers['Content-Type'].includes('text/event-stream'),
    'all events received': () => complete,
  });
}

export function handleSummary(data) {
  return writeSummary(data, 'streaming-sse');
}

