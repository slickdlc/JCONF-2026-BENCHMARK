import os
import glob
import numpy as np
import pandas as pd

scenarios = ["io-bound", "cpu-bound", "db-pool", "streaming-sse"]
profiles = ["mvc-platform", "mvc-virtual", "webflux"]

print("| Escenario | Modelo | Total Requests | Latencia p95 (ms) | Latencia Media (ms) | Errores | Tasa Error (%) |")
print("|:---|:---|:---:|:---:|:---:|:---:|:---:|")

for sc in scenarios:
    for pr in profiles:
        csv_file = os.path.join("results", f"{sc}-{pr}.csv")
        if not os.path.exists(csv_file):
            continue
        try:
            # Read only metric_name and metric_value to be fast and memory-efficient
            df = pd.read_csv(csv_file, usecols=['metric_name', 'metric_value'], low_memory=False)
            
            # Duration metrics
            dur_df = df[df['metric_name'] == 'http_req_duration']
            durations = dur_df['metric_value'].dropna().values
            
            # Failed metrics
            failed_df = df[df['metric_name'] == 'http_req_failed']
            total_reqs = len(failed_df)
            errors = int((failed_df['metric_value'] == 1).sum()) if total_reqs > 0 else 0
            err_rate = (errors / total_reqs * 100) if total_reqs > 0 else 0.0
            
            if len(durations) > 0:
                p95 = float(np.percentile(durations, 95))
                avg = float(np.mean(durations))
            else:
                p95, avg = 0.0, 0.0
                
            print(f"| {sc} | {pr} | {total_reqs:,} | {p95:.1f} ms | {avg:.1f} ms | {errors:,} | {err_rate:.2f}% |")
        except Exception as e:
            print(f"| {sc} | {pr} | Error: {e} | - | - | - | - |")
