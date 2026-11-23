#!/usr/bin/env python3
"""
Benchmark analyzer (v2 methodology).

Reads the per-step k6 summaries written by load-tests/gcp/lib.js (handleSummary)
plus the per-execution CPU/provenance files written by
scripts/run-incluster-benchmarks.* and produces:

  <runset>/report.md          per scenario/profile/step table (mean +- 95% CI across runs)
  <runset>/summary.csv        same data, machine readable
  <runset>/charts/*.png       achieved throughput / p95 / error-rate vs OFFERED load

Rules that fix the biases of the previous analysis:
  * Latency percentiles use ONLY successful responses (expected_response:true).
    Fast failures can never make a variant look "faster".
  * Throughput = successful requests / step duration (ok_rps), never total requests.
  * Each load step is analysed in isolation; the warm-up stage is excluded.
  * Results are aggregated across N repetitions (mean, stdev, 95% CI).
  * "Max sustainable throughput" = highest offered step meeting the scenario SLO.

Usage:
  python scripts/analyze_results.py results/runs/<RUNSET>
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


def metric(metrics, name, step, *extra):
    """Fetches a per-step sub-metric from a k6 summary (key format of lib.js thresholds)."""
    tags = ",".join([f"scenario:{step}", *extra])
    m = metrics.get(f"{name}{{{tags}}}")
    return m["values"] if m else None


def step_rows(summary):
    """Extracts one row per load step from a k6 summary written by lib.js."""
    meta, metrics = summary["meta"], summary["metrics"]
    step_s = float(meta.get("step_seconds") or 45)
    scenario = meta["scenario"]
    lat_metric = SLO.get(scenario, {}).get("latency_metric", "http_req_duration")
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
            "step": step, "target_rps": target,
            "ok_rps": reqs * (1 - fail_rate) / step_s,
            "err_pct": fail_rate * 100, "dropped": dropped,
            "p50": lat.get("med"), "p95": lat.get("p(95)"), "p99": lat.get("p(99)"),
            "checks_pct": None if checks is None else checks * 100,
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


def validate_downstream(path):
    """Exit 0 if every step of the WireMock validation run is clean, else 1."""
    with open(path, encoding="utf-8-sig") as fh:
        rows = step_rows(json.load(fh))
    ok_all = True
    print("\nDownstream (WireMock) validation")
    print(f"{'target':>7} {'ok_rps':>8} {'err%':>6} {'dropped':>8} {'overhead_p99(ms)':>17}  verdict")
    for r in rows:
        ov = r.get("overhead_p99")
        ok = r["err_pct"] == 0 and r["dropped"] == 0 and ov is not None and ov <= 50
        ok_all &= ok
        print(f"{r['target_rps']:>7} {r['ok_rps']:>8.1f} {r['err_pct']:>6.2f} {r['dropped']:>8} "
              f"{(ov if ov is not None else float('nan')):>17.1f}  {'PASS' if ok else 'FAIL'}")
    print("RESULT:", "PASS - downstream is not a bottleneck" if ok_all else
          "FAIL - downstream adds queueing; I/O results would measure WireMock")
    return 0 if ok_all else 1


def load_runset(run_dir):
    rows, cpu = [], {}
    for f in sorted(glob.glob(os.path.join(run_dir, "*-summary.json"))):
        if os.path.basename(f).startswith("downstream-validation"):
            continue
        with open(f, encoding="utf-8-sig") as fh:
            rows.extend(step_rows(json.load(fh)))
        cpu_file = f.replace("-summary.json", "-cpu.json")
        if os.path.exists(cpu_file):
            with open(cpu_file, encoding="utf-8-sig") as fh:
                cpu[os.path.basename(f).replace("-summary.json", "")] = json.load(fh)
    return rows, cpu


def aggregate(rows):
    """Groups by (scenario, profile, step) and computes mean / CI across runs."""
    groups = defaultdict(list)
    for r in rows:
        groups[(r["scenario"], r["profile"], r["target_rps"])].append(r)
    out = []
    fields = ["ok_rps", "err_pct", "dropped", "p50", "p95", "p99", "complete_pct", "ttfb_p95"]
    for (sc, pr, tgt), rs in sorted(groups.items()):
        agg = {"scenario": sc, "profile": pr, "target_rps": tgt, "n_runs": len(rs)}
        for f in fields:
            vals = [r.get(f) for r in rs if r.get(f) is not None]
            if vals:
                mean, sd, ci = ci95(vals)
                agg[f], agg[f + "_sd"], agg[f + "_ci"] = mean, sd, ci
        out.append(agg)
    return out


def slo_p99(scenario):
    if scenario == "streaming-sse":
        events = int(os.environ.get("SSE_EVENTS", "200"))
        interval = int(os.environ.get("SSE_INTERVAL_MS", "25"))
        return 1.2 * events * interval
    return SLO[scenario]["p99_ms"]


def max_sustainable(agg, scenario, profile):
    """Highest offered step that meets the SLO (p99, error rate, no dropped iterations,
    achieved >= 95% of offered). Returns (target, ok_rps) or (None, None)."""
    bound = slo_p99(scenario)
    best = (None, None)
    for a in sorted((x for x in agg if x["scenario"] == scenario and x["profile"] == profile),
                    key=lambda x: x["target_rps"]):
        p99 = a.get("p99")
        meets = (p99 is not None and p99 <= bound
                 and a.get("err_pct", 100) <= SLO[scenario]["max_err"] * 100
                 and a.get("dropped", 0) == 0
                 and a.get("ok_rps", 0) >= 0.95 * a["target_rps"])
        if meets:
            best = (a["target_rps"], a["ok_rps"])
        else:
            break  # first failing step = knee; do not count later lucky steps
    return best


def fmt(a, f, digits=1):
    v = a.get(f)
    if v is None or (isinstance(v, float) and math.isnan(v)):
        return "-"
    ci = a.get(f + "_ci")
    if ci is None or math.isnan(ci):
        return f"{v:.{digits}f}"
    return f"{v:.{digits}f} ±{ci:.{digits}f}"



def write_report(run_dir, agg, cpu):
    scenarios = sorted({a["scenario"] for a in agg})
    lines = ["# Benchmark report", "",
             f"Run set: `{os.path.basename(os.path.normpath(run_dir))}`", ""]
    manifest = os.path.join(run_dir, "manifest.json")
    if os.path.exists(manifest):
        with open(manifest, encoding="utf-8-sig") as fh:
            m = json.load(fh)
        lines += [f"- git: `{m.get('git_sha')}`{' (DIRTY tree)' if m.get('git_dirty') else ''}",
                  f"- runs: {m.get('runs')}  seed: {m.get('seed')}",
                  "- images: " + ", ".join(f"{k}=`{str(v)[-19:]}`" for k, v in (m.get('images') or {}).items()),
                  ""]
        bad = [e for e in m.get("executions", []) if str(e.get("restarts", "0")) not in ("0", "")]
        if bad:
            lines += ["> **WARNING**: pod restarts during: " +
                      ", ".join(f"{e['scenario']}/{e['profile']}/run{e['run']}" for e in bad), ""]

    lines += ["Latency = successful responses only. `ok_rps` = successful req/s. "
              "Values = mean ±95% CI across runs (no CI when n=1).", ""]

    for sc in scenarios:
        lines += [f"## {sc}", "", f"_Theory_: {THEORY.get(sc, '')}", "",
                  f"SLO for max sustainable throughput: p99 ≤ {slo_p99(sc):.0f} ms, "
                  f"errors ≤ {SLO[sc]['max_err'] * 100:.0f}%, no dropped iterations, ok_rps ≥ 95% of offered.", ""]
        lines += ["| Model | Max sustainable (offered rps) | ok_rps at that step |", "|:--|--:|--:|"]
        for pr in sorted({a["profile"] for a in agg if a["scenario"] == sc}):
            tgt, ok = max_sustainable(agg, sc, pr)
            lines.append(f"| {LABELS.get(pr, pr)} | {tgt if tgt else '< first step'} | "
                         f"{'-' if ok is None else f'{ok:.1f}'} |")
        lines.append("")
        sse = sc == "streaming-sse"
        lines += [f"| Model | offered | ok_rps | p50 | p95 | p99 | err% | dropped |"
                  f"{' complete% | ttfb p95 |' if sse else ''} n |",
                  f"|:--|--:|--:|--:|--:|--:|--:|--:|{'--:|--:|' if sse else ''}--:|"]
        for a in (x for x in agg if x["scenario"] == sc):
            extra = f" {fmt(a, 'complete_pct')} | {fmt(a, 'ttfb_p95')} |" if sse else ""
            lines.append(f"| {LABELS.get(a['profile'], a['profile'])} | {a['target_rps']} | {fmt(a, 'ok_rps')} | "
                         f"{fmt(a, 'p50')} | {fmt(a, 'p95')} | {fmt(a, 'p99')} | {fmt(a, 'err_pct', 2)} | "
                         f"{fmt(a, 'dropped', 0)} |{extra} {a['n_runs']} |")
        lines.append("")
        cpu_rows = [(k, v) for k, v in sorted(cpu.items()) if k.startswith(sc + "-")]
        if cpu_rows:
            lines += ["Resource usage over the whole scenario (cgroup cpu.stat) — shows where the bottleneck was:", "",
                      "| execution | SUT cores | SUT throttled (s) | Postgres cores | WireMock cores |",
                      "|:--|--:|--:|--:|--:|"]
            for k, v in cpu_rows:
                def g(comp, f):
                    return v.get(comp, {}).get(f, "-")
                lines.append(f"| {k} | {g('sut', 'avg_cores')} | {g('sut', 'throttled_s')} | "
                             f"{g('postgres', 'avg_cores')} | {g('wiremock', 'avg_cores')} |")
            lines.append("")

    path = os.path.join(run_dir, "report.md")
    with open(path, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
    print(f"Report written: {path}")


def write_csv(run_dir, agg):
    import csv
    path = os.path.join(run_dir, "summary.csv")
    head = ["scenario", "profile", "target_rps", "n_runs"]
    keys = head + sorted({k for a in agg for k in a.keys()} - set(head))
    with open(path, "w", newline="", encoding="utf-8") as fh:
        w = csv.DictWriter(fh, fieldnames=keys)
        w.writeheader()
        w.writerows(agg)
    print(f"CSV written: {path}")



def _nan0(v):
    return 0 if v is None or (isinstance(v, float) and math.isnan(v)) else v


def plot(run_dir, agg):
    try:
        import matplotlib
        matplotlib.use("Agg")
        import matplotlib.pyplot as plt
    except ImportError:
        print("matplotlib not installed; skipping charts")
        return
    charts = os.path.join(run_dir, "charts")
    os.makedirs(charts, exist_ok=True)
    for sc in sorted({a["scenario"] for a in agg}):
        fig, axes = plt.subplots(1, 3, figsize=(18, 5.5))
        lat_label = "stream duration p99 (ms)" if sc == "streaming-sse" else "p99 latency, OK only (ms)"
        max_t = 0
        for pr in sorted({a["profile"] for a in agg if a["scenario"] == sc}):
            pts = sorted((a for a in agg if a["scenario"] == sc and a["profile"] == pr),
                         key=lambda a: a["target_rps"])
            x = [p["target_rps"] for p in pts]
            max_t = max(max_t, max(x))
            style = dict(marker="o", color=COLORS.get(pr), label=LABELS.get(pr, pr), capsize=3)
            axes[0].errorbar(x, [p.get("ok_rps") for p in pts],
                             yerr=[_nan0(p.get("ok_rps_ci")) for p in pts], **style)
            axes[1].errorbar(x, [p.get("p99") if p.get("p99") is not None else float("nan") for p in pts],
                             yerr=[_nan0(p.get("p99_ci")) for p in pts], **style)
            axes[2].errorbar(x, [p.get("err_pct") for p in pts],
                             yerr=[_nan0(p.get("err_pct_ci")) for p in pts], **style)
        axes[0].plot([0, max_t], [0, max_t], "k--", lw=1, label="ideal (achieved = offered)")
        axes[1].axhline(slo_p99(sc), color="grey", ls=":", label="SLO p99")
        axes[1].set_yscale("log")
        for ax, title, yl in zip(axes, ["Achieved vs offered", "Tail latency", "Errors"],
                                 ["successful req/s", lat_label, "error %"]):
            ax.set_title(f"{sc} — {title}", fontweight="bold")
            ax.set_xlabel("offered load (req/s)" if sc != "streaming-sse" else "offered new streams/s")
            ax.set_ylabel(yl)
            ax.grid(alpha=0.3)
            ax.legend(fontsize=8)
        plt.tight_layout()
        out = os.path.join(charts, f"{sc}.png")
        plt.savefig(out, dpi=200)
        plt.close(fig)
        print(f"Chart written: {out}")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("run_dir", nargs="?", help="results/runs/<RUNSET> (default: latest)")
    ap.add_argument("--validate-downstream", metavar="SUMMARY_JSON")
    args = ap.parse_args()

    if args.validate_downstream:
        sys.exit(validate_downstream(args.validate_downstream))
    if not args.run_dir:
        runs = sorted(d for d in glob.glob(os.path.join("results", "runs", "*")) if os.path.isdir(d))
        if not runs:
            ap.error("no run_dir given and results/runs/ is empty")
        args.run_dir = runs[-1]

    rows, cpu = load_runset(args.run_dir)
    if not rows:
        sys.exit(f"No *-summary.json found in {args.run_dir}")
    agg = aggregate(rows)
    write_report(args.run_dir, agg, cpu)
    write_csv(args.run_dir, agg)
    plot(args.run_dir, agg)


if __name__ == "__main__":
    main()

