#!/usr/bin/env python3
"""
LEGACY Benchmark Results Plotter (v1 results in results/*.csv).

For v2 runs (results/runs/<RUNSET>) use scripts/analyze_results.py, which plots
achieved-vs-offered throughput, tail latency and errors per load step with
confidence intervals across repetitions.

Fix applied here: latency percentiles now use ONLY successful responses
(previously fast failures made the variant with 94% errors look the fastest).
"""

import os
import glob
import json
import pandas as pd
import matplotlib.pyplot as plt

RESULTS_DIR = os.path.join(os.path.dirname(__file__), "..", "results")
CHARTS_DIR = os.path.join(RESULTS_DIR, "charts")

os.makedirs(CHARTS_DIR, exist_ok=True)

# Styling configuration for slides
plt.style.use('seaborn-v0_8-whitegrid' if 'seaborn-v0_8-whitegrid' in plt.style.available else 'default')
plt.rcParams['font.sans-serif'] = 'Arial'
plt.rcParams['font.size'] = 12
plt.rcParams['axes.titlesize'] = 14
plt.rcParams['axes.titleweight'] = 'bold'

COLORS = {
    'mvc-platform': '#E74C3C', # Red
    'mvc-virtual':  '#2ECC71', # Green
    'webflux':      '#3498DB', # Blue
}

LABELS = {
    'mvc-platform': 'Spring MVC (Platform Threads)',
    'mvc-virtual':  'Spring MVC (Virtual Threads)',
    'webflux':      'Spring WebFlux (Reactive)',
}

def parse_csv_metrics(csv_path):
    """Parses k6 CSV output for response times and request rates."""
    try:
        df = pd.read_csv(csv_path)
        return df
    except Exception as e:
        print(f"Warning: Could not parse {csv_path}: {e}")
        return None

def plot_scenario_comparison(scenario_name):
    """Plots comparative charts for a scenario across all 3 variants."""
    csv_files = glob.glob(os.path.join(RESULTS_DIR, f"{scenario_name}-*.csv"))
    if not csv_files:
        print(f"No CSV results found for scenario: {scenario_name}")
        return

    fig, (ax1, ax2) = plt.subplots(1, 2, figsize=(14, 6))

    summary_data = []

    for f in csv_files:
        variant = os.path.basename(f).replace(f"{scenario_name}-", "").replace(".csv", "")
        df = parse_csv_metrics(f)
        if df is None:
            continue

        # Successful requests only, for BOTH throughput and latency.
        success_df = df[(df['metric_name'] == 'http_req_failed') & (df['metric_value'] == 0)]
        valid_durations = df[(df['metric_name'] == 'http_req_duration')
                             & (df['expected_response'].astype(str) == 'True')]['metric_value']
        total = len(df[df['metric_name'] == 'http_req_failed'])

        if not valid_durations.empty:
            summary_data.append({
                'variant': variant,
                'p50': valid_durations.quantile(0.50),
                'p95': valid_durations.quantile(0.95),
                'p99': valid_durations.quantile(0.99),
                'count': len(success_df),
                'err_pct': 100.0 * (total - len(success_df)) / total if total else 0.0,
            })

    if not summary_data:
        print(f"Insufficient metric data for {scenario_name}")
        return

    summary_df = pd.DataFrame(summary_data)

    # 1. Latency Bar Chart (p95 and p99)
    x = range(len(summary_df))
    width = 0.35
    ax1.bar([i - width/2 for i in x], summary_df['p95'], width=width, label='p95 latency (ms)', color='#34495E')
    ax1.bar([i + width/2 for i in x], summary_df['p99'], width=width, label='p99 latency (ms)', color='#E67E22')
    ax1.set_xticks(list(x))
    ax1.set_xticklabels([f"{LABELS.get(v, v)}\n(errors {e:.1f}%)"
                         for v, e in zip(summary_df['variant'], summary_df['err_pct'])], rotation=15)
    ax1.set_ylabel('Latency of successful responses (ms)')
    ax1.set_title(f'Latency Comparison — {scenario_name.upper()}')
    ax1.legend()

    # 2. Total Requests / Throughput
    ax2.bar(
        [LABELS.get(v, v) for v in summary_df['variant']],
        summary_df['count'],
        color=[COLORS.get(v, '#95A5A6') for v in summary_df['variant']]
    )
    ax2.set_ylabel('Total Completed Requests')
    ax2.set_title(f'Throughput Comparison — {scenario_name.upper()}')
    plt.setp(ax2.get_xticklabels(), rotation=15)

    plt.tight_layout()
    chart_file = os.path.join(CHARTS_DIR, f"{scenario_name}_comparison.png")
    plt.savefig(chart_file, dpi=300)
    print(f"Chart saved: {chart_file}")
    plt.close()

def main():
    print("Generating charts for benchmark results...")
    scenarios = ["io-bound", "cpu-bound", "db-pool", "streaming-sse"]
    for sc in scenarios:
        plot_scenario_comparison(sc)
    print(f"All available charts exported to {CHARTS_DIR}")

if __name__ == "__main__":
    main()
