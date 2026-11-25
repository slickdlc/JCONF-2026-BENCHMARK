#!/usr/bin/env python3
"""
Benchmark analyzer + incremental planner (v3 methodology).

Reads the per-step k6 summaries written by load-tests/gcp/lib.js (handleSummary)
plus the per-execution provenance files written by scripts/run-incluster-benchmarks.*
(manifest.json, *-prometheus.json, *-cpu.json) and produces:

  <out>/report.md          per scenario/profile/step table (mean +- 95% CI across runs)
  <out>/summary.csv        same data, machine readable
  <out>/charts/*.png       achieved throughput / p99 / errors / SUT CPU vs OFFERED load

Rules:
  * Latency percentiles use ONLY successful responses (expected_response:true).
  * Throughput = successful requests / step duration (ok_rps), never total requests.
  * Each load step is analysed in isolation; the warm-up stage is excluded.
  * Results are aggregated across N repetitions (mean, stdev, 95% CI).
  * RESTART CONTAMINATION: if the SUT container restarted during an execution, every
    step that had not finished before the first restart is EXCLUDED. The restart time
    comes from the manifest (restart_epochs) or, for older run sets, from the first
    gap in the Prometheus scrape series. Steps completed before it remain valid.
  * SUT CPU is reported PER STEP (Prometheus process_cpu_usage x ActiveProcessorCount),
    not averaged over the whole scenario (warm-up and pauses diluted it, and the
    cgroup counters reset on container restart).
  * "Max sustainable throughput" = highest offered step at which a MAJORITY of runs
    meet the SLO (p99, error rate, dropped iterations <= 0.1% of offered, ok_rps >= 95%
    of offered). A single noisy run can no longer disqualify a step.
  * BASELINE REUSE: with --baseline (or "baseline" in the manifest, written by the
    runner in -Baseline mode) valid steps of a previous run set are merged with the new
    one. For the same (scenario, profile, step, run) a valid new result replaces the
    baseline one; invalid results never replace valid ones.

Usage:
  python scripts/analyze_results.py results/runs/<RUNSET>
  python scripts/analyze_results.py results/runs/<NEW> --baseline results/runs/<OLD>
  python scripts/analyze_results.py results/runs/<RUNSET> --out <DIR>
  python scripts/analyze_results.py --make-plan results/runs/<OLD> --plan-out plan.json
  python scripts/analyze_results.py --validate-downstream <downstream-validation-summary.json>
"""

import argparse
import glob
import json
import math
import os
import re
import statistics
import sys
from collections import defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STEPS_FILE = os.path.join(ROOT, "load-tests", "gcp", "steps.json")

# Student-t 97.5% quantiles for small samples (df = n-1). Avoids a scipy dependency.
T975 = {1: 12.706, 2: 4.303, 3: 3.182, 4: 2.776, 5: 2.571, 6: 2.447, 7: 2.365,
        8: 2.306, 9: 2.262, 10: 2.228, 15: 2.131, 20: 2.086, 30: 2.042}

# Per-scenario SLO used to compute "max sustainable throughput".
#   latency_metric: which k6 trend defines the SLO (ok responses only)
#   p99_ms: p99 bound; None -> derived (SSE: 1.2 x nominal stream duration)
SLO = {
    "io-bound":      {"latency_metric": "http_req_duration", "p99_ms": 1000, "max_err": 0.01},
    "cpu-bound":     {"latency_metric": "http_req_duration", "p99_ms": 500,  "max_err": 0.01},
    "db-pool":       {"latency_metric": "http_req_duration", "p99_ms": 250,  "max_err": 0.01},
    "streaming-sse": {"latency_metric": "sse_stream_duration_ms", "p99_ms": None, "max_err": 0.01},
}
# Tolerated dropped iterations (k6 could not start the iteration on time) per step,
# as a fraction of the offered requests. 0.1% = 27 iterations at 600 rps x 45 s.
MAX_DROPPED_FRACTION = 0.001

THEORY = {
    "io-bound": "Ideal latency ~300 ms (slowest downstream). mvc-platform knee ~= 50 Tomcat threads / 0.3 s ~= 166 rps.",
    "cpu-bound": "Bounded by 2 vCPU. All models should plateau at the same CPU-limited rps; differences = per-request overhead.",
    "db-pool": "Pool = 10 connections, 20 ms pg_sleep per query -> theoretical max ~= 500 rps for EVERY model.",
    "streaming-sse": "200 events x 25 ms = 5 s per stream. mvc-platform producer pool = 50 threads -> ~10 new streams/s; above that, streams queue.",
}

COLORS = {"mvc-platform": "#E74C3C", "mvc-virtual": "#2ECC71",
          "mvc-virtual-bulkhead": "#F39C12", "webflux": "#3498DB"}
LABELS = {"mvc-platform": "MVC Platform Threads", "mvc-virtual": "MVC Virtual Threads",
          "mvc-virtual-bulkhead": "MVC Virtual Threads + Bulkhead", "webflux": "WebFlux"}

# Defaults of lib.js buildSteppedOptions (used when a summary has no meta.schedule).
DEFAULT_GRACEFUL_STOP_S = {"streaming-sse": 60}
DEFAULT_GAP_S = 5
# Prometheus scrape interval is 5 s: a hole longer than this means the target was down.
SCRAPE_GAP_S = 12


def ci95(values):
    """Returns (mean, stdev, half-width of the 95% CI). n=1 -> CI = nan."""
    vals = [v for v in values if v is not None and not (isinstance(v, float) and math.isnan(v))]
    if not vals:
        return float("nan"), float("nan"), float("nan")
    mean = statistics.fmean(vals)
    if len(vals) < 2:
        return mean, float("nan"), float("nan")
    sd = statistics.stdev(vals)
    df = len(vals) - 1
    t = T975.get(df) or T975[min(T975, key=lambda k: abs(k - df))]
    return mean, sd, t * sd / math.sqrt(len(vals))


def _is_nan(v):
    return v is None or (isinstance(v, float) and math.isnan(v))


def load_json(path):
    with open(path, encoding="utf-8-sig") as fh:
        return json.load(fh)


def metric(metrics, name, step, *extra):
    """Fetches a per-step sub-metric from a k6 summary (key format of lib.js thresholds)."""
    tags = ",".join([f"scenario:{step}", *extra])
    m = metrics.get(f"{name}{{{tags}}}")
    return m["values"] if m else None


def load_step_config():
    if not os.path.exists(STEPS_FILE):
        sys.exit(f"Missing {STEPS_FILE}")
    return load_json(STEPS_FILE)


# ------------------------------------------------------------------------------
# Step schedule (relative seconds since the k6 test started)
# ------------------------------------------------------------------------------
def step_schedule(meta, metrics):
    """{step_name: (start_s, end_s)} relative to k6 start, end including gracefulStop.
    New summaries carry meta.schedule (lib.js). Older ones are reconstructed with the
    same algorithm as lib.js buildSteppedOptions: warm-up first (if any), then each
    step back-to-back separated by duration + gracefulStop + gap."""
    sched = (meta.get("schedule") or {}).get("scenarios")
    if sched:
        return {name: (s["start_s"], s["start_s"] + s["duration_s"] + s.get("graceful_stop_s", 0))
                for name, s in sched.items()}
    scenario = meta.get("scenario")
    step_s = float(meta.get("step_seconds") or 45)
    grace = DEFAULT_GRACEFUL_STOP_S.get(scenario, 10)
    # Warm-up duration is not in old summaries; these are the script defaults used by
    # every run set before v3 (verified against the Prometheus request-rate series).
    warm = {"io-bound": 30, "cpu-bound": 30, "db-pool": 30, "streaming-sse": 20,
            "downstream-validation": 15}.get(scenario, 30)
    steps = sorted({re.match(r"^http_reqs\{scenario:(step_\d+)\}$", k).group(1)
                    for k in metrics if re.match(r"^http_reqs\{scenario:(step_\d+)\}$", k)},
                   key=lambda s: int(s.split("_")[1]))
    out, t = {}, 0.0
    if "http_reqs{scenario:warmup}" in metrics:
        out["warmup"] = (0.0, warm + grace)
        t = warm + grace + DEFAULT_GAP_S
    for s in steps:
        out[s] = (t, t + step_s + grace)
        t += step_s + grace + DEFAULT_GAP_S
    return out


def step_rows(summary):
    """Extracts one row per load step from a k6 summary written by lib.js."""
    meta, metrics = summary["meta"], summary["metrics"]
    step_s = float(meta.get("step_seconds") or 45)
    scenario = meta["scenario"]
    lat_metric = SLO.get(scenario, {}).get("latency_metric", "http_req_duration")
    sched = step_schedule(meta, metrics)
    rows = []
    for key in metrics:
        m = re.match(r"^http_reqs\{scenario:(step_\d+)\}$", key)
        if not m:
            continue
        step = m.group(1)
        target = int(step.split("_")[1])
        reqs = metrics[key]["values"].get("count", 0)
        failed = metric(metrics, "http_req_failed", step) or {}
        fail_rate = failed.get("rate", 0.0) or 0.0
        dropped = (metric(metrics, "dropped_iterations", step) or {}).get("count", 0)
        if lat_metric == "http_req_duration":
            lat = metric(metrics, "http_req_duration", step, "expected_response:true") or {}
        else:
            lat = metric(metrics, lat_metric, step) or {}
        checks = (metric(metrics, "checks", step) or {}).get("rate")
        row = {
            "scenario": scenario, "profile": meta["profile"], "run": str(meta.get("run")),
            "step": step, "target_rps": target, "reqs": reqs,
            "ok_rps": reqs * (1 - fail_rate) / step_s,
            "err_pct": fail_rate * 100, "dropped": dropped,
            "p50": lat.get("med"), "p95": lat.get("p(95)"), "p99": lat.get("p(99)"),
            "checks_pct": None if checks is None else checks * 100,
            "rel_start": sched.get(step, (None, None))[0],
            "rel_end": sched.get(step, (None, None))[1],
            "step_seconds": step_s,
        }
        if scenario == "streaming-sse":
            complete = (metric(metrics, "sse_complete_stream", step) or {}).get("rate")
            row["complete_pct"] = None if complete is None else complete * 100
            ttfb = metric(metrics, "sse_ttfb_ms", step) or {}
            row["ttfb_p95"] = ttfb.get("p(95)")
        if scenario == "downstream-validation":
            ov = metric(metrics, "downstream_overhead_ms", step) or {}
            row["overhead_p99"] = ov.get("p(99)")
        rows.append(row)
    return sorted(rows, key=lambda r: r["target_rps"])


def validate_downstream(path, max_clean_out=None):
    """Prints the WireMock validation table. Exit 0 if every step is clean, else 1.
    max_clean_out: writes the highest offered rate up to which ALL steps were clean
    (0 if the first one failed); the runner uses it to cap the io-bound steps."""
    rows = step_rows(load_json(path))
    ok_all, max_clean, broken = True, 0, False
    print("\nDownstream (WireMock) validation")
    print(f"{'target':>7} {'ok_rps':>8} {'err%':>6} {'dropped':>8} {'overhead_p99(ms)':>17}  verdict")
    for r in rows:
        ov = r.get("overhead_p99")
        ok = r["err_pct"] == 0 and r["dropped"] == 0 and ov is not None and ov <= 50
        ok_all &= ok
        if ok and not broken:
            max_clean = r["target_rps"]
        broken |= not ok
        print(f"{r['target_rps']:>7} {r['ok_rps']:>8.1f} {r['err_pct']:>6.2f} {r['dropped']:>8} "
              f"{(ov if ov is not None else float('nan')):>17.1f}  {'PASS' if ok else 'FAIL'}")
    print("RESULT:", "PASS - downstream is not a bottleneck" if ok_all else
          f"PARTIAL - WireMock is clean up to {max_clean} rps (io-bound valid up to {max_clean // 3} rps)")
    if max_clean_out:
        with open(max_clean_out, "w", encoding="utf-8") as fh:
            fh.write(str(max_clean))
    return 0 if ok_all else 1


# ------------------------------------------------------------------------------
# Execution provenance: wall-clock mapping, restarts, per-step CPU
# ------------------------------------------------------------------------------
def exec_key(scenario, profile, run):
    return f"{scenario}-{profile}-run{run}"


def load_manifest(run_dir):
    """manifest.json (PowerShell runner) or, for the bash runner, executions.jsonl
    (one JSON execution per line) plus manifest-meta.json."""
    path = os.path.join(run_dir, "manifest.json")
    if os.path.exists(path):
        return load_json(path)
    manifest = {}
    meta = os.path.join(run_dir, "manifest-meta.json")
    if os.path.exists(meta):
        manifest.update(load_json(meta))
    jsonl = os.path.join(run_dir, "executions.jsonl")
    if os.path.exists(jsonl):
        with open(jsonl, encoding="utf-8-sig") as fh:
            manifest["executions"] = [json.loads(line) for line in fh if line.strip()]
    return manifest


def prom_series(prom, name):
    """First series of a Prometheus export as [(epoch, float)], or []."""
    res = (prom or {}).get(name) or []
    if isinstance(res, dict):
        res = [res]
    if not res:
        return []
    return [(float(t), float(v)) for t, v in res[0].get("values", [])
            if v not in ("NaN", "+Inf", "-Inf")]


def first_restart_epoch(execution, prom):
    """Epoch of the FIRST container restart during the execution, or None.
    Candidates (earliest wins): manifest restart_epochs (v3 runner: K8s 'Killing'
    events + lastState.terminated.finishedAt) and the first hole > SCRAPE_GAP_S in
    the SUT Prometheus scrape series (the moment the JVM stopped answering; the only
    source for run sets <= v2)."""
    restarts = str(execution.get("restarts", "0") or "0")
    if restarts in ("0", ""):
        return None
    candidates = [float(e) for e in (execution.get("restart_epochs") or []) if e]
    ts = [t for t, _ in prom_series(prom, "jvm_threads_live")]
    for a, b in zip(ts, ts[1:]):
        if b - a > SCRAPE_GAP_S:
            candidates.append(a)
            break
    if candidates:
        return min(candidates)
    # Restarted but no evidence of when: be conservative, the whole execution is suspect.
    return float(execution.get("start", 0))


def k6_start_epoch(meta, execution):
    """Wall-clock k6 start: meta.started_epoch (v3) or the manifest start (k6 starts
    ~1 s after it is recorded; negligible against 45 s steps)."""
    if meta.get("started_epoch"):
        return float(meta["started_epoch"])
    return float(execution.get("start", 0)) + 1.0 if execution else None


def active_processors(run_dir, key):
    path = os.path.join(run_dir, f"{key}-jvmflags.txt")
    if os.path.exists(path):
        with open(path, encoding="utf-8-sig") as fh:
            m = re.search(r"ActiveProcessorCount=(\d+)", fh.read())
            if m:
                return int(m.group(1))
    return 2


def step_cpu_cores(prom, abs_start, abs_end, cpus):
    """Mean SUT CPU (cores) over the steady part of a step: skips the first 10 s
    (ramp) and the graceful stop. process_cpu_usage is a 0..1 fraction of the
    ActiveProcessorCount CPUs visible to the JVM."""
    pts = [v for t, v in prom_series(prom, "process_cpu_usage") if abs_start + 10 <= t <= abs_end]
    return statistics.fmean(pts) * cpus if pts else None


def load_runset(run_dir, source=None):
    """Rows for every step of every execution in run_dir, annotated with validity,
    wall-clock time, per-step CPU and the source run set."""
    source = source or os.path.basename(os.path.normpath(run_dir))
    manifest = load_manifest(run_dir)
    executions = {exec_key(e["scenario"], e["profile"], e["run"]): e
                  for e in manifest.get("executions", [])}
    rows, cpu = [], {}
    for f in sorted(glob.glob(os.path.join(run_dir, "*-summary.json"))):
        if os.path.basename(f).startswith("downstream-validation"):
            continue
        summary = load_json(f)
        key = os.path.basename(f).replace("-summary.json", "")
        execution = executions.get(key, {})
        prom_file = os.path.join(run_dir, f"{key}-prometheus.json")
        prom = load_json(prom_file) if os.path.exists(prom_file) else None
        t0 = k6_start_epoch(summary["meta"], execution)
        restart_at = first_restart_epoch(execution, prom) if execution else None
        cpus = active_processors(run_dir, key)
        # NOTE: manifest k6_exit is NOT used for validity. In run sets <= v2 it holds the
        # whole k6 stdout (PowerShell function output) and an exit 1 can come from
        # `kubectl exec` itself while the summary is complete. Objective checks instead:
        # a step without requests was not executed (k6 aborted before reaching it).
        for r in step_rows(summary):
            r["source"] = source
            r["exec"] = key
            r["valid"], r["invalid_reason"] = True, ""
            if t0 is not None and r["rel_start"] is not None:
                r["abs_start"], r["abs_end"] = t0 + r["rel_start"], t0 + r["rel_end"]
                r["cpu_cores"] = step_cpu_cores(prom, r["abs_start"], r["abs_end"], cpus)
                if restart_at is not None and restart_at < r["abs_end"]:
                    r["valid"], r["invalid_reason"] = False, "pod restart"
            if r["valid"] and not r.get("reqs"):
                r["valid"], r["invalid_reason"] = False, "step not executed"
            rows.append(r)
        cpu_file = os.path.join(run_dir, f"{key}-cpu.json")
        if os.path.exists(cpu_file):
            cpu[key] = load_json(cpu_file)
    return rows, cpu, manifest


def resolve_run_dir(path):
    if path and not os.path.isabs(path) and not os.path.isdir(path):
        path = os.path.join(ROOT, path)
    return path


def load_chain(run_dir, _seen=None):
    """Rows of run_dir merged with its WHOLE baseline chain (manifest baseline_dir,
    recursively): run C (baseline B, baseline A) -> A + B + C, newest valid result wins.
    Lets every incremental phase use the previous phase as its baseline."""
    seen = _seen or set()
    key = os.path.abspath(run_dir)
    if key in seen:
        sys.exit(f"Baseline cycle detected at {run_dir}")
    seen.add(key)
    rows, cpu, manifest = load_runset(run_dir)
    chain = [os.path.basename(os.path.normpath(run_dir))]
    base = resolve_run_dir(manifest.get("baseline_dir"))
    if base and os.path.abspath(base) != key:
        if not os.path.isdir(base):
            sys.exit(f"Baseline run set not found: {base}")
        base_rows, _, _, base_chain = load_chain(base, seen)
        rows = merge_with_baseline(rows, base_rows)
        chain += base_chain
    return rows, cpu, manifest, chain


def merge_with_baseline(new_rows, base_rows):
    """Union of both run sets per (scenario, profile, step, run). A VALID new result
    replaces the baseline one; an invalid new result never replaces a valid baseline."""
    merged = {}
    for r in base_rows:
        merged[(r["scenario"], r["profile"], r["target_rps"], r["run"])] = r
    for r in new_rows:
        k = (r["scenario"], r["profile"], r["target_rps"], r["run"])
        old = merged.get(k)
        if old is None or r["valid"] or not old["valid"]:
            merged[k] = r
    return list(merged.values())



# ------------------------------------------------------------------------------
# Aggregation + SLO
# ------------------------------------------------------------------------------
AGG_FIELDS = ["ok_rps", "err_pct", "dropped", "p50", "p95", "p99", "complete_pct", "ttfb_p95", "cpu_cores"]


def slo_p99(scenario):
    if scenario == "streaming-sse":
        events = int(os.environ.get("SSE_EVENTS", "200"))
        interval = int(os.environ.get("SSE_INTERVAL_MS", "25"))
        return 1.2 * events * interval
    return SLO[scenario]["p99_ms"]


def meets_slo(r):
    """Per-RUN SLO verdict of one step."""
    sc, tgt = r["scenario"], r["target_rps"]
    p99 = r.get("p99")
    offered = tgt * float(r.get("step_seconds") or 45)
    return (p99 is not None and p99 <= slo_p99(sc)
            and (r.get("err_pct") or 0) <= SLO[sc]["max_err"] * 100
            and (r.get("dropped") or 0) <= MAX_DROPPED_FRACTION * offered
            and (r.get("ok_rps") or 0) >= 0.95 * tgt)


def aggregate(rows):
    """Groups VALID rows by (scenario, profile, step): mean / CI across runs.
    Steps where every run is invalid are kept (n_runs=0) so the report shows the gap."""
    groups, excluded = defaultdict(list), defaultdict(list)
    for r in rows:
        k = (r["scenario"], r["profile"], r["target_rps"])
        (groups if r["valid"] else excluded)[k].append(r)
    out = []
    for k in sorted(set(groups) | set(excluded)):
        sc, pr, tgt = k
        rs = groups.get(k, [])
        agg = {"scenario": sc, "profile": pr, "target_rps": tgt, "n_runs": len(rs),
               "n_excluded": len(excluded.get(k, [])),
               "n_slo_ok": sum(1 for r in rs if meets_slo(r)),
               "sources": ",".join(sorted({r["source"] for r in rs}))}
        for f in AGG_FIELDS:
            vals = [r.get(f) for r in rs if not _is_nan(r.get(f))]
            if vals:
                mean, sd, ci = ci95(vals)
                agg[f], agg[f + "_sd"], agg[f + "_ci"] = mean, sd, ci
        out.append(agg)
    return out


def max_sustainable(agg, scenario, profile):
    """Highest offered step at which a MAJORITY of the valid runs meet the SLO.
    Walks the steps upwards and stops at the first failing step (the knee): later
    lucky steps never count. Returns (target, ok_rps, censored):
    censored=True when even the highest VALID step passed (real limit is higher). The
    planner uses it to decide whether to extend the steps upwards."""
    pts = sorted((a for a in agg if a["scenario"] == scenario and a["profile"] == profile
                  and a["n_runs"] > 0), key=lambda a: a["target_rps"])
    best = (None, None)
    for a in pts:
        if a["n_slo_ok"] * 2 > a["n_runs"]:
            best = (a["target_rps"], a.get("ok_rps"))
        else:
            return best[0], best[1], False
    return best[0], best[1], bool(pts)


def sustainable_label(agg, scenario, profile, tgt, censored):
    if tgt is None:
        return "< first step"
    if not censored:
        return str(tgt)
    excluded_above = any(a["scenario"] == scenario and a["profile"] == profile and a["n_runs"] == 0
                         and a["target_rps"] > tgt for a in agg)
    return f"≥ {tgt} (higher steps excluded)" if excluded_above else f"≥ {tgt} (no knee yet)"


def fmt(a, f, digits=1):
    v = a.get(f)
    if _is_nan(v):
        return "-"
    ci = a.get(f + "_ci")
    if _is_nan(ci):
        return f"{v:.{digits}f}"
    return f"{v:.{digits}f} ±{ci:.{digits}f}"



# ------------------------------------------------------------------------------
# Report / CSV / charts
# ------------------------------------------------------------------------------
def _report_header(run_dir, rows, manifest, baseline_dir):
    lines = ["# Benchmark report", "",
             f"Run set: `{os.path.basename(os.path.normpath(run_dir))}`"
             + (f" merged with baseline chain `{baseline_dir}`" if baseline_dir else ""),
             ""]
    if manifest:
        lines += [f"- git: `{manifest.get('git_sha')}`{' (DIRTY tree)' if manifest.get('git_dirty') else ''}",
                  f"- runs: {manifest.get('runs')}  seed: {manifest.get('seed')}",
                  "- images: " + ", ".join(f"{k}=`{str(v)[-19:]}`" for k, v in (manifest.get('images') or {}).items()),
                  ""]
        if manifest.get("downstream_max_clean_rps") is not None:
            lines += [f"- WireMock validated clean up to {manifest['downstream_max_clean_rps']} rps "
                      f"(io-bound valid up to {int(manifest['downstream_max_clean_rps']) // 3} rps)", ""]
    sources = sorted({r["source"] for r in rows})
    if len(sources) > 1:
        lines += ["Sources: " + ", ".join(f"`{s}`" for s in sources)
                  + " — column `src` shows which run set provided each step (valid new results "
                    "replace baseline ones for the same step and run).", ""]
    by_exec = defaultdict(list)
    for r in rows:
        if not r["valid"]:
            by_exec[(r["exec"], r["source"], r["invalid_reason"])].append(r["target_rps"])
    if by_exec:
        lines += ["> **Excluded steps**: the SUT restarted (or k6 failed) before these steps finished; "
                  "they are NOT used in any number below. Steps completed before the restart are kept.", ">"]
        for (ex, src, why), tgts in sorted(by_exec.items()):
            lines.append(f"> - `{ex}` ({src}, {why}): steps {', '.join(str(t) for t in sorted(tgts))}")
        lines.append("")
    lines += ["Latency = successful responses only. `ok_rps` = successful req/s. "
              "`SUT cores` = mean process CPU during the steady part of the step (limit 2). "
              "Values = mean ±95% CI across VALID runs (no CI when n=1). "
              "`slo` = runs meeting the SLO / valid runs.", ""]
    return lines, len(sources) > 1


def _report_cpu_details(sc, cpu):
    cpu_rows = [(k, v) for k, v in sorted(cpu.items()) if k.startswith(sc + "-")]
    if not cpu_rows:
        return []
    lines = ["<details><summary>cgroup cpu.stat over the whole execution (this run set only; "
             "invalid if the container restarted)</summary>", "",
             "| execution | SUT cores | SUT throttled (s) | Postgres cores | WireMock cores |",
             "|:--|--:|--:|--:|--:|"]
    for k, v in cpu_rows:
        def g(comp, f):
            return v.get(comp, {}).get(f, "-")
        lines.append(f"| {k} | {g('sut', 'avg_cores')} | {g('sut', 'throttled_s')} | "
                     f"{g('postgres', 'avg_cores')} | {g('wiremock', 'avg_cores')} |")
    return lines + ["", "</details>", ""]



def write_report(out_dir, run_dir, agg, rows, cpu, manifest, baseline_dir):
    lines, multi = _report_header(run_dir, rows, manifest, baseline_dir)
    for sc in sorted({a["scenario"] for a in agg}):
        lines += [f"## {sc}", "", f"_Theory_: {THEORY.get(sc, '')}", "",
                  f"SLO per run: p99 ≤ {slo_p99(sc):.0f} ms, errors ≤ {SLO[sc]['max_err'] * 100:.0f}%, "
                  f"dropped ≤ {MAX_DROPPED_FRACTION * 100:.1f}% of offered, ok_rps ≥ 95% of offered. "
                  "A step is sustainable when a majority of runs meet it.", ""]
        lines += ["| Model | Max sustainable (offered) | ok_rps at that step | SUT cores at that step |",
                  "|:--|--:|--:|--:|"]
        for pr in sorted({a["profile"] for a in agg if a["scenario"] == sc}):
            tgt, ok, censored = max_sustainable(agg, sc, pr)
            at = next((a for a in agg if a["scenario"] == sc and a["profile"] == pr
                       and a["target_rps"] == tgt), {})
            label = sustainable_label(agg, sc, pr, tgt, censored)
            lines.append(f"| {LABELS.get(pr, pr)} | {label} | {'-' if ok is None else f'{ok:.1f}'} | "
                         f"{fmt(at, 'cpu_cores', 2)} |")
        lines.append("")
        sse = sc == "streaming-sse"
        lines += [f"| Model | offered | ok_rps | p50 | p95 | p99 | err% | dropped |"
                  f"{' complete% | ttfb p95 |' if sse else ''} SUT cores | slo | n |{' src |' if multi else ''}",
                  f"|:--|--:|--:|--:|--:|--:|--:|--:|{'--:|--:|' if sse else ''}--:|--:|--:|{':--|' if multi else ''}"]
        for a in (x for x in agg if x["scenario"] == sc):
            extra = f" {fmt(a, 'complete_pct')} | {fmt(a, 'ttfb_p95')} |" if sse else ""
            n = f"{a['n_runs']}" + (f" (+{a['n_excluded']} excl.)" if a["n_excluded"] else "")
            slo = f"{a['n_slo_ok']}/{a['n_runs']}" if a["n_runs"] else "-"
            src = f" {a['sources'] or '-'} |" if multi else ""
            lines.append(f"| {LABELS.get(a['profile'], a['profile'])} | {a['target_rps']} | {fmt(a, 'ok_rps')} | "
                         f"{fmt(a, 'p50')} | {fmt(a, 'p95')} | {fmt(a, 'p99')} | {fmt(a, 'err_pct', 2)} | "
                         f"{fmt(a, 'dropped', 0)} |{extra} {fmt(a, 'cpu_cores', 2)} | {slo} | {n} |{src}")
        lines.append("")
        lines += _report_cpu_details(sc, cpu)

    path = os.path.join(out_dir, "report.md")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
    print(f"Report written: {path}")


def write_csv(out_dir, agg):
    import csv
    path = os.path.join(out_dir, "summary.csv")
    head = ["scenario", "profile", "target_rps", "n_runs"]
    keys = head + sorted({k for a in agg for k in a.keys()} - set(head))
    with open(path, "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=keys)
        w.writeheader()
        w.writerows(agg)
    print(f"CSV written: {path}")


def _nan0(v):
    return 0 if _is_nan(v) else v


def plot(out_dir, agg):
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("matplotlib not installed; skipping charts")
        return
    charts = os.path.join(out_dir, "charts")
    os.makedirs(charts, exist_ok=True)
    for sc in sorted({a["scenario"] for a in agg}):
        fig, axes = plt.subplots(1, 4, figsize=(24, 5.5))
        lat_label = "stream duration p99 (ms)" if sc == "streaming-sse" else "p99 latency, OK only (ms)"
        max_t = 0
        for pr in sorted({a["profile"] for a in agg if a["scenario"] == sc}):
            pts = sorted((a for a in agg if a["scenario"] == sc and a["profile"] == pr and a["n_runs"] > 0),
                         key=lambda a: a["target_rps"])
            if not pts:
                continue
            x = [p["target_rps"] for p in pts]
            max_t = max(max_t, max(x))
            style = dict(marker="o", color=COLORS.get(pr), label=LABELS.get(pr, pr), capsize=3)
            for ax, f in zip(axes, ["ok_rps", "p99", "err_pct", "cpu_cores"]):
                ax.errorbar(x, [float("nan") if _is_nan(p.get(f)) else p[f] for p in pts],
                            yerr=[_nan0(p.get(f + "_ci")) for p in pts], **style)
        axes[0].plot([0, max_t], [0, max_t], "k--", lw=1, label="ideal (achieved = offered)")
        axes[1].axhline(slo_p99(sc), color="grey", ls=":", label="SLO p99")
        axes[1].set_yscale("log")
        axes[3].axhline(2.0, color="grey", ls=":", label="CPU limit (2 vCPU)")
        axes[3].set_ylim(bottom=0)
        for ax, title, yl in zip(axes, ["Achieved vs offered", "Tail latency", "Errors", "SUT CPU"],
                                 ["successful req/s", lat_label, "error %", "cores"]):
            ax.set_title(f"{sc} — {title}", fontweight="bold")
            ax.set_xlabel("offered load (req/s)" if sc != "streaming-sse" else "offered new streams/s")
            ax.set_ylabel(yl)
            ax.grid(alpha=0.3)
            if ax.get_legend_handles_labels()[0]:
                ax.legend(fontsize=8)
        plt.tight_layout()
        out = os.path.join(charts, f"{sc}.png")
        plt.savefig(out, dpi=200)
        plt.close(fig)
        print(f"Chart written: {out}")



# ------------------------------------------------------------------------------
# Incremental planner: run ONLY what the baseline is missing
# ------------------------------------------------------------------------------
PROFILES = ["mvc-platform", "mvc-virtual", "mvc-virtual-bulkhead", "webflux"]
SCENARIO_PROFILES = {  # the bulkhead only exists on /api/aggregate
    "io-bound": PROFILES,
    "cpu-bound": [p for p in PROFILES if p != "mvc-virtual-bulkhead"],
    "db-pool": [p for p in PROFILES if p != "mvc-virtual-bulkhead"],
    "streaming-sse": [p for p in PROFILES if p != "mvc-virtual-bulkhead"],
}


def make_plan(baseline_dir, runs, scenarios=None, profiles=None, downstream_max_rps=None, gaps_only=False):
    """Compares load-tests/gcp/steps.json with the VALID steps of the baseline run set.
    For each (scenario, profile, run) it schedules exactly the steps that:
      * are missing in the baseline or were invalidated (pod restart, k6 failure), AND
      * are worth measuring: extension steps above the highest baseline step are only
        added while the profile shows NO knee (still SLO-compliant at its top step) and
        never above steps.json profile_max (e.g. mvc-platform io-bound dies at 200 rps).
    io-bound steps above downstream_max_rps/3 are dropped (WireMock would be measured).
    Returns {"baseline": ..., "items": [{scenario, profile, run, steps:[...], reason}]}."""
    cfg = load_step_config()
    base_rows, _, base_manifest, _ = load_chain(baseline_dir)
    agg = aggregate(base_rows)
    valid = defaultdict(set)      # (sc, pr, run) -> valid targets
    measured = defaultdict(set)   # (sc, pr)      -> targets measured in any run
    for r in base_rows:
        measured[(r["scenario"], r["profile"])].add(r["target_rps"])
        if r["valid"]:
            valid[(r["scenario"], r["profile"], r["run"])].add(r["target_rps"])
    # Steps that were sustainable in the baseline (majority of runs meet the SLO).
    sustainable = defaultdict(set)
    for a in agg:
        if a["n_runs"] and a["n_slo_ok"] * 2 > a["n_runs"]:
            sustainable[(a["scenario"], a["profile"])].add(a["target_rps"])

    items = []
    for sc in scenarios or list(SCENARIO_PROFILES):
        if sc not in cfg:
            continue
        for pr in SCENARIO_PROFILES[sc]:
            if profiles and pr not in profiles:
                continue
            steps = sorted(cfg[sc]["steps"])
            cap = (cfg[sc].get("profile_max") or {}).get(pr)
            if cap:
                steps = [s for s in steps if s <= cap]
            if sc == "io-bound" and downstream_max_rps:
                steps = [s for s in steps if s * 3 <= downstream_max_rps]
            top_measured = max(measured[(sc, pr)], default=0)
            _, _, censored = max_sustainable(agg, sc, pr)
            # No knee observed -> extend upwards. Knee observed -> nothing new above it.
            # gaps_only: never extend; only re-run/complete steps the baseline already had.
            if (gaps_only or not censored) and top_measured:
                steps = [s for s in steps if s <= top_measured]
            for run in range(1, runs + 1):
                have = valid[(sc, pr, str(run))]
                todo = [s for s in steps if s not in have]
                if not todo:
                    continue
                if not have:
                    reason = "no valid baseline execution"
                elif all(s > top_measured for s in todo):
                    reason = f"extend above {top_measured} (no knee yet)"
                else:
                    reason = "re-run steps invalidated in the baseline (pod restart / k6 failure)"
                # Warm the fresh JVM at the highest load that was sustainable in the
                # baseline below the first step to run: the new steps then start from a
                # JIT/pool state comparable to the baseline, where they came after the
                # lower steps of the same execution. None -> script default warm-up.
                below = [s for s in sustainable[(sc, pr)] if s < min(todo)]
                items.append({"scenario": sc, "profile": pr, "run": run, "steps": todo,
                              "warmup_rate": max(below) if below else None,
                              "reason": reason})
    return {"baseline": os.path.basename(os.path.normpath(baseline_dir)),
            "baseline_dir": os.path.relpath(os.path.abspath(baseline_dir), ROOT).replace("\\", "/"),
            "baseline_git_sha": base_manifest.get("git_sha"),
            "baseline_images": base_manifest.get("images", {}),
            "runs": runs, "items": items}


def print_plan(plan):
    total = 0
    print(f"\nIncremental plan against baseline {plan['baseline']} (runs={plan['runs']})")
    print(f"{'scenario':<14} {'profile':<22} {'run':>3}  {'steps':<32} {'warm-up':>8}  reason")
    for it in plan["items"]:
        per_step = 45 + (60 if it["scenario"] == "streaming-sse" else 10) + 5
        total += 45 + 15 + len(it["steps"]) * per_step + 60
        warm = it.get("warmup_rate") or "default"
        print(f"{it['scenario']:<14} {it['profile']:<22} {it['run']:>3}  "
              f"{','.join(map(str, it['steps'])):<32} {warm:>8}  {it['reason']}")
    print(f"-> {len(plan['items'])} executions, ~{total / 60:.0f} min "
          "(incl. warm-up and ~60 s pod restart each)")



def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("run_dir", nargs="?", help="results/runs/<RUNSET> (default: latest)")
    ap.add_argument("--baseline", metavar="RUN_DIR", help="merge valid steps of this run set")
    ap.add_argument("--out", metavar="DIR", help="output dir for report/csv/charts (default: run_dir)")
    ap.add_argument("--validate-downstream", metavar="SUMMARY_JSON")
    ap.add_argument("--max-clean-out", metavar="FILE", help="with --validate-downstream: write max clean rps")
    ap.add_argument("--make-plan", metavar="BASELINE_DIR", help="print/write the incremental plan")
    ap.add_argument("--plan-out", metavar="PLAN_JSON")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--scenarios", help="comma-separated subset for --make-plan")
    ap.add_argument("--profiles", help="comma-separated subset for --make-plan")
    ap.add_argument("--downstream-max-rps", type=int, help="cap io-bound steps at this/3 in --make-plan")
    ap.add_argument("--gaps-only", action="store_true",
                    help="--make-plan: only invalidated/missing baseline steps, no extension upwards")
    args = ap.parse_args()

    if args.validate_downstream:
        sys.exit(validate_downstream(args.validate_downstream, args.max_clean_out))
    if args.make_plan:
        plan = make_plan(args.make_plan, args.runs,
                         args.scenarios.split(",") if args.scenarios else None,
                         args.profiles.split(",") if args.profiles else None,
                         args.downstream_max_rps, args.gaps_only)
        print_plan(plan)
        if args.plan_out:
            with open(args.plan_out, "w", encoding="utf-8") as fh:
                json.dump(plan, fh, indent=1)
            print(f"Plan written: {args.plan_out}")
        return

    if not args.run_dir:
        runs = sorted(d for d in glob.glob(os.path.join(ROOT, "results", "runs", "*")) if os.path.isdir(d))
        if not runs:
            ap.error("no run_dir given and results/runs/ is empty")
        args.run_dir = runs[-1]

    if args.baseline:
        # Explicit baseline: run_dir alone + the baseline's whole chain.
        rows, cpu, manifest = load_runset(args.run_dir)
        base = resolve_run_dir(args.baseline)
        if not os.path.isdir(base):
            sys.exit(f"Baseline run set not found: {base}")
        base_rows, _, _, base_chain = load_chain(base)
        rows = merge_with_baseline(rows, base_rows)
        chain = [os.path.basename(os.path.normpath(args.run_dir))] + base_chain
    else:
        rows, cpu, manifest, chain = load_chain(args.run_dir)
    baseline = " <- ".join(chain[1:]) if len(chain) > 1 else None
    if not rows:
        sys.exit(f"No *-summary.json found in {args.run_dir}")
    out_dir = args.out or args.run_dir
    os.makedirs(out_dir, exist_ok=True)
    agg = aggregate(rows)
    write_report(out_dir, args.run_dir, agg, rows, cpu, manifest, baseline)
    write_csv(out_dir, agg)
    plot(out_dir, agg)


if __name__ == "__main__":
    main()

