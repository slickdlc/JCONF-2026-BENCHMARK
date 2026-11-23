"""
LEGACY summary for v1 (closed-model, single-run) results in results/*.csv.

Known biases fixed in scripts/analyze_results.py (use that for v2 runs):
  * v1 mixed warm-up/ramp/cooldown in one percentile
  * v1 computed latency over ALL requests (fast failures looked "fast").
This version at least separates successful-response latency and ok throughput.
"""
import os
import glob
import numpy as np
import pandas as pd

scenarios = ["io-bound", "cpu-bound", "db-pool", "streaming-sse"]
profiles = ["mvc-platform", "mvc-virtual", "webflux"]

print("| Escenario | Modelo | Total Requests | OK Requests | Latencia OK p95 (ms) | Latencia OK media (ms) | Errores | Tasa Error (%) |")
print("|:---|:---|:---:|:---:|:---:|:---:|:---:|:---:|")

for sc in scenarios:
    for pr in profiles:
        csv_file = os.path.join("results", f"{sc}-{pr}.csv")
        if not os.path.exists(csv_file):
            continue
        try:
            df = pd.read_csv(csv_file, usecols=['metric_name', 'metric_value', 'expected_response'],
                             low_memory=False)

            dur_df = df[df['metric_name'] == 'http_req_duration']
            ok_durations = dur_df[dur_df['expected_response'].astype(str) == 'True']['metric_value'].dropna().values

            failed_df = df[df['metric_name'] == 'http_req_failed']
            total_reqs = len(failed_df)
            errors = int((failed_df['metric_value'] == 1).sum()) if total_reqs > 0 else 0
            err_rate = (errors / total_reqs * 100) if total_reqs > 0 else 0.0

            if len(ok_durations) > 0:
                p95 = float(np.percentile(ok_durations, 95))
                avg = float(np.mean(ok_durations))
            else:
                p95, avg = float('nan'), float('nan')

            print(f"| {sc} | {pr} | {total_reqs:,} | {len(ok_durations):,} | {p95:.1f} ms | {avg:.1f} ms | "
                  f"{errors:,} | {err_rate:.2f}% |")
        except Exception as e:
            print(f"| {sc} | {pr} | Error: {e} | - | - | - | - | - |")
