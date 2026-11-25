// ==============================================================================
// Shared helpers for the GCP benchmark scenarios.
//
// METHODOLOGY
//  - OPEN workload model (constant-arrival-rate). The previous closed model
//    (ramping-vus + sleep) made throughput a function of latency and hid
//    queueing (coordinated omission). Here the offered load is fixed per step;
//    if the SUT cannot keep up, latency grows and/or k6 reports
//    `dropped_iterations` -> both are visible and comparable.
//  - Stepped load: one k6 scenario per step, run back-to-back via startTime.
//    k6 tags every sample with `scenario`, so each step is analysed in
//    isolation (no more mixing warm-up, ramp and cooldown in one p95).
//  - Steps are configurable via env vars without editing code:
//        STEPS=50,100,200  STEP_DURATION=45s  WARMUP_RATE=20  WARMUP_DURATION=30s
//  - handleSummary writes a compact per-step JSON (SUMMARY_PATH) that
//    scripts/analyze_results.py consumes. Raw samples: --out csv=*.csv.gz.
// ==============================================================================

// Default steps of every scenario (shared with scripts/analyze_results.py --make-plan).
// The runner overrides them with STEPS=... to execute only what a baseline is missing.
const STEP_CONFIG = JSON.parse(open('./steps.json'));

export function stepsFor(scenarioName) {
  const cfg = STEP_CONFIG[scenarioName];
  if (!cfg || !Array.isArray(cfg.steps)) throw new Error(`steps.json has no steps for ${scenarioName}`);
  return cfg.steps;
}

// Actual schedule of the scenarios built by buildSteppedOptions(). handleSummary
// runs in a VU whose init code has executed too, so this is populated there.
// Written into the summary meta so the analyzer can map every step to wall-clock
// time (CPU per step, restart contamination) without guessing the offsets.
let SCHEDULE = null;

export function parseSteps(defaultSteps) {
  const raw = __ENV.STEPS;
  if (!raw) return defaultSteps;
  return raw.split(',').map((s) => parseInt(s.trim(), 10)).filter((n) => n > 0);
}

export function durationToSeconds(d) {
  const m = /^(\d+)(ms|s|m)$/.exec(d);
  if (!m) throw new Error(`Unsupported duration: ${d}`);
  const v = parseInt(m[1], 10);
  return m[2] === 'ms' ? v / 1000 : m[2] === 'm' ? v * 60 : v;
}

/**
 * Builds k6 `options` with a `warmup` scenario (excluded from analysis) and one
 * `step_<rate>` constant-arrival-rate scenario per rate, back-to-back.
 * Dummy thresholds per step force k6 to export per-step sub-metrics.
 *
 * cfg: steps, stepDuration, warmupRate, warmupDuration,
 *      expectedLatencyS (latency near saturation, sizes VUs via Little's law),
 *      maxVUsCap (hard VU cap per step), gapSeconds, gracefulStop,
 *      extraTrendMetrics (custom Trend names to export per step)
 */
export function buildSteppedOptions(cfg) {
  const steps = parseSteps(cfg.steps);
  const stepDuration = __ENV.STEP_DURATION || cfg.stepDuration;
  const warmupRate = parseInt(__ENV.WARMUP_RATE || cfg.warmupRate, 10);
  const warmupDuration = __ENV.WARMUP_DURATION || cfg.warmupDuration;
  const gracefulStop = cfg.gracefulStop || '10s';
  const gap = cfg.gapSeconds === undefined ? 5 : cfg.gapSeconds;
  const cap = parseInt(__ENV.MAX_VUS_CAP || cfg.maxVUsCap, 10);

  const scenarios = {};
  const thresholds = {};
  const schedule = {};
  let t = 0;

  const add = (name, rate, duration) => {
    schedule[name] = {
      rate,
      start_s: t,
      duration_s: durationToSeconds(duration),
      graceful_stop_s: durationToSeconds(gracefulStop),
    };
    const nominal = Math.ceil(rate * cfg.expectedLatencyS * 1.5) + 5;
    scenarios[name] = {
      executor: 'constant-arrival-rate',
      rate,
      timeUnit: '1s',
      duration,
      preAllocatedVUs: Math.min(nominal, cap),
      maxVUs: cap,
      startTime: `${t}s`,
      gracefulStop,
      tags: { step: name, target_rps: String(rate) },
    };
    t += durationToSeconds(duration) + durationToSeconds(gracefulStop) + gap;
    thresholds[`http_req_duration{scenario:${name}}`] = ['max>=0'];
    thresholds[`http_req_duration{scenario:${name},expected_response:true}`] = ['max>=0'];
    thresholds[`http_req_failed{scenario:${name}}`] = ['rate>=0'];
    thresholds[`http_reqs{scenario:${name}}`] = ['count>=0'];
    thresholds[`dropped_iterations{scenario:${name}}`] = ['count>=0'];
    thresholds[`checks{scenario:${name}}`] = ['rate>=0'];
    (cfg.extraTrendMetrics || []).forEach((m) => {
      thresholds[`${m}{scenario:${name}}`] = ['max>=0'];
    });
    (cfg.extraRateMetrics || []).forEach((m) => {
      thresholds[`${m}{scenario:${name}}`] = ['rate>=0'];
    });
  };

  if (warmupRate > 0) add('warmup', warmupRate, warmupDuration);
  steps.forEach((rate) => add(`step_${String(rate).padStart(4, '0')}`, rate, stepDuration));

  SCHEDULE = { step_seconds: durationToSeconds(stepDuration), gap_s: gap, scenarios: schedule };

  return {
    scenarios,
    thresholds,
    summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'p(99.9)', 'max', 'count'],
  };
}


/**
 * handleSummary helper: writes the full k6 summary (with per-step sub-metrics)
 * plus run metadata to SUMMARY_PATH and prints a compact per-step table.
 * ok_rps = successful requests / step duration (NOT including failures).
 */
export function writeSummary(data, scenarioName) {
  const path = __ENV.SUMMARY_PATH || `/results/${scenarioName}-summary.json`;
  // Real step duration of THIS script (it was hard-coded to 45s before).
  const stepSeconds = SCHEDULE ? SCHEDULE.step_seconds : durationToSeconds(__ENV.STEP_DURATION || '45s');
  const meta = {
    scenario: scenarioName,
    profile: __ENV.PROFILE || 'unknown',
    run: __ENV.RUN_ID || '1',
    target: __ENV.TARGET_URL || '',
    git_sha: __ENV.GIT_SHA || '',
    image: __ENV.IMAGE || '',
    step_seconds: stepSeconds,
    steps_env: __ENV.STEPS || '',
    schedule: SCHEDULE,
    // Wall-clock start of the k6 test: maps every step to Prometheus/K8s timestamps.
    started_epoch: data.state && data.state.testRunDurationMs
      ? (Date.now() - data.state.testRunDurationMs) / 1000
      : null,
    finished_at: new Date().toISOString(),
  };

  const f = (x) => (x === undefined || x === null ? '-' : Number(x).toFixed(1));
  const lines = [
    `\n== ${scenarioName} / ${meta.profile} / run ${meta.run} ==`,
    'step        target   ok_rps   p50(ms)   p95(ms)   p99(ms)   err%  dropped',
  ];
  Object.keys(data.metrics)
    .filter((k) => k.startsWith('http_reqs{scenario:step_'))
    .sort()
    .forEach((k) => {
      const step = /scenario:([^}]+)/.exec(k)[1];
      const reqs = data.metrics[k].values.count || 0;
      const ok = data.metrics[`http_req_duration{scenario:${step},expected_response:true}`];
      const fail = data.metrics[`http_req_failed{scenario:${step}}`];
      const drop = data.metrics[`dropped_iterations{scenario:${step}}`];
      const failRate = fail ? fail.values.rate : 0;
      const v = ok ? ok.values : {};
      lines.push(
        `${step.padEnd(11)} ${step.replace('step_', '').replace(/^0+/, '').padStart(6)}  ` +
        `${((reqs * (1 - failRate)) / stepSeconds).toFixed(1).padStart(7)}  ` +
        `${f(v.med).padStart(8)}  ${f(v['p(95)']).padStart(8)}  ${f(v['p(99)']).padStart(8)}  ` +
        `${(failRate * 100).toFixed(2).padStart(5)}  ${String(drop ? drop.values.count : 0).padStart(7)}`
      );
    });

  const out = { stdout: lines.join('\n') + '\n' };
  out[path] = JSON.stringify({ meta, metrics: data.metrics }, null, 1);
  return out;
}
