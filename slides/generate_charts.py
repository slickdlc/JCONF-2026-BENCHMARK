#!/usr/bin/env python3
"""
Regenerates individual 16:9, large-font (>=18pt) charts for JCONF 2026 slides
from results/runs/20261125-014530/summary.csv and 20261124-222519 CPU stats.
"""

import json
import os
import glob
import numpy as np
import pandas as pd
import matplotlib.pyplot as plt
import matplotlib.ticker as ticker

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
SUMMARY_CSV = os.path.join(ROOT, "results", "runs", "20261125-014530", "summary.csv")
CPU_JSON_DIR = os.path.join(ROOT, "results", "runs", "20261124-222519")
OUT_DIR = os.path.join(os.path.dirname(__file__), "assets", "charts")
os.makedirs(OUT_DIR, exist_ok=True)

# Dark conference theme matching slides/index.html
BG_COLOR = "#0B1120"
PANEL_COLOR = "#111827"
GRID_COLOR = "#1F2937"
TEXT_COLOR = "#F8FAFC"
MUTED_COLOR = "#94A3B8"

plt.rcParams.update({
    "figure.facecolor": BG_COLOR,
    "axes.facecolor": PANEL_COLOR,
    "axes.edgecolor": "#334155",
    "axes.labelcolor": TEXT_COLOR,
    "axes.titlecolor": TEXT_COLOR,
    "xtick.color": MUTED_COLOR,
    "ytick.color": MUTED_COLOR,
    "text.color": TEXT_COLOR,
    "font.family": "sans-serif",
    "font.sans-serif": ["Segoe UI", "Inter", "DejaVu Sans", "Arial"],
    "font.size": 18,
    "axes.titlesize": 22,
    "axes.titleweight": "bold",
    "axes.labelsize": 19,
    "xtick.labelsize": 17,
    "ytick.labelsize": 17,
    "legend.fontsize": 17,
    "legend.facecolor": "#0F172A",
    "legend.edgecolor": "#334155",
    "grid.color": GRID_COLOR,
    "grid.linestyle": "--",
    "grid.linewidth": 1.0,
})

PROFILES = {
    "mvc-platform": {"label": "MVC Platform (50 hilos)", "color": "#F43F5E", "marker": "o", "ls": "-"},
    "mvc-virtual":  {"label": "MVC Virtual Threads",      "color": "#10B981", "marker": "s", "ls": "-"},
    "mvc-virtual-bulkhead": {"label": "MVC VT + Bulkhead (50)", "color": "#F59E0B", "marker": "^", "ls": "--"},
    "webflux":      {"label": "WebFlux (Netty)",          "color": "#38BDF8", "marker": "D", "ls": "-"},
}

def new_fig():
    fig, ax = plt.subplots(figsize=(12.8, 7.2), dpi=150)
    ax.grid(True, alpha=0.8)
    ax.spines["top"].set_visible(False)
    ax.spines["right"].set_visible(False)
    return fig, ax

def plot_series(ax, sub, x_col, y_col, ci_col=None, profiles_order=None):
    if profiles_order is None:
        profiles_order = ["mvc-platform", "mvc-virtual", "mvc-virtual-bulkhead", "webflux"]
    for prof in profiles_order:
        p = sub[sub["profile"] == prof].sort_values(x_col)
        if p.empty:
            continue
        style = PROFILES[prof]
        x = p[x_col].values
        y = p[y_col].values
        ax.plot(x, y, label=style["label"], color=style["color"],
                marker=style["marker"], markersize=9, linewidth=3.2, linestyle=style["ls"])
        if ci_col and ci_col in p.columns:
            ci = p[ci_col].fillna(0).values
            ax.fill_between(x, np.maximum(0, y - ci), y + ci, color=style["color"], alpha=0.14)

def save_fig(fig, filename):
    path = os.path.join(OUT_DIR, filename)
    fig.tight_layout(pad=1.6)
    fig.savefig(path, dpi=150, facecolor=BG_COLOR)
    plt.close(fig)
    print(f"Saved {path}")

def main():
    df = pd.read_csv(SUMMARY_CSV)

    # 1. I/O-bound: Achieved vs Offered (Slide 9)
    io_df = df[df["scenario"] == "io-bound"]
    fig, ax = new_fig()
    max_x = 1200
    ax.plot([0, max_x], [0, max_x], color="#64748B", linestyle=":", linewidth=2.2, label="Ideal (1:1)")
    plot_series(ax, io_df, "target_rps", "ok_rps", "ok_rps_ci", ["mvc-platform", "mvc-virtual", "webflux"])
    ax.axvline(166, color="#F43F5E", linestyle="--", alpha=0.5, linewidth=1.8)
    ax.annotate("Techo teórico\n50 / 0,3s ≈ 166 rps", xy=(166, 199), xytext=(260, 310),
                fontsize=16, color="#FDA4AF",
                arrowprops=dict(arrowstyle="->", color="#FDA4AF", lw=1.8))
    ax.annotate("n = 1 (límite WireMock)", xy=(1200, 1200), xytext=(830, 1120),
                fontsize=15, color="#94A3B8",
                arrowprops=dict(arrowstyle="->", color="#94A3B8", lw=1.5))
    ax.set_title("I/O-bound (fan-out 100/200/300 ms): Throughput efectivo")
    ax.set_xlabel("Carga ofrecida (req/s)")
    ax.set_ylabel("Throughput exitoso (ok_rps)")
    ax.set_xlim(0, 1260)
    ax.set_ylim(0, 1300)
    ax.legend(loc="upper left")
    save_fig(fig, "io-throughput.png")

    # 2. I/O-bound: Tail Latency p99 log scale (Slide 10)
    fig, ax = new_fig()
    plot_series(ax, io_df, "target_rps", "p99", None, ["mvc-platform", "mvc-virtual", "webflux"])
    ax.set_yscale("log")
    ax.yaxis.set_major_formatter(ticker.FuncFormatter(lambda y, _: f"{int(y):,} ms" if y >= 1 else f"{y} ms"))
    ax.annotate("300 rps: 0% errores\npero p99 = 9,023 ms", xy=(300, 9023), xytext=(430, 6200),
                fontsize=17, fontweight="bold", color="#FDA4AF",
                arrowprops=dict(arrowstyle="->", color="#FDA4AF", lw=2))
    ax.annotate("VT y WebFlux:\np99 ≈ 302–308 ms", xy=(1000, 308), xytext=(680, 160),
                fontsize=17, fontweight="bold", color="#6EE7B7",
                arrowprops=dict(arrowstyle="->", color="#6EE7B7", lw=2))
    ax.set_title("I/O-bound: Latencia de cola p99 (solo respuestas OK)")
    ax.set_xlabel("Carga ofrecida (req/s)")
    ax.set_ylabel("Latencia p99 (ms, escala log)")
    ax.set_xlim(0, 1260)
    ax.set_ylim(100, 16000)
    ax.legend(loc="center right")
    save_fig(fig, "io-latency.png")

    # 3. I/O-bound: CPU cores (Slide 11)
    fig, ax = new_fig()
    plot_series(ax, io_df, "target_rps", "cpu_cores", "cpu_cores_ci", ["mvc-platform", "mvc-virtual", "webflux"])
    ax.annotate("1000 rps:\nVT = 0,86 cores\nWebFlux = 0,25 cores\n(3,4× más CPU)",
                xy=(1000, 0.856), xytext=(610, 0.92),
                fontsize=17, fontweight="bold", color="#FDE68A",
                bbox=dict(boxstyle="round,pad=0.4", facecolor="#1E293B", edgecolor="#F59E0B", lw=1.5),
                arrowprops=dict(arrowstyle="->", color="#FDE68A", lw=2))
    ax.set_title("I/O-bound: Consumo de CPU del SUT (límite 2 vCPU)")
    ax.set_xlabel("Carga ofrecida (req/s)")
    ax.set_ylabel("CPU promedio (cores)")
    ax.set_xlim(0, 1260)
    ax.set_ylim(0, 1.35)
    ax.legend(loc="upper left")
    save_fig(fig, "io-cpu.png")

    # 4. I/O-bound: Bulkhead Errors & Latency (Slide 12)
    fig, ax = new_fig()
    plot_series(ax, io_df, "target_rps", "err_pct", "err_pct_ci",
                ["mvc-platform", "mvc-virtual", "mvc-virtual-bulkhead", "webflux"])
    ax.annotate("Bulkhead Semaphore(50):\nlimita a 170 rps\ny descarta el exceso (503)",
                xy=(400, 56.9), xytext=(120, 62),
                fontsize=17, fontweight="bold", color="#FCD34D",
                bbox=dict(boxstyle="round,pad=0.4", facecolor="#1E293B", edgecolor="#F59E0B", lw=1.5),
                arrowprops=dict(arrowstyle="->", color="#FCD34D", lw=2))
    ax.set_title("I/O-bound: Tasa de errores HTTP 503 con Bulkhead")
    ax.set_xlabel("Carga ofrecida (req/s)")
    ax.set_ylabel("Errores (%)")
    ax.set_xlim(0, 650)
    ax.set_ylim(-3, 82)
    ax.legend(loc="lower right")
    save_fig(fig, "io-bulkhead-errors.png")

    # 5. CPU-bound: Throughput + p99 (Slide 13)
    cpu_df = df[df["scenario"] == "cpu-bound"]
    fig, ax = new_fig()
    ax.plot([0, 3000], [0, 3000], color="#64748B", linestyle=":", linewidth=2.2, label="Ideal (1:1)")
    plot_series(ax, cpu_df, "target_rps", "ok_rps", "ok_rps_ci", ["mvc-platform", "mvc-virtual", "webflux"])
    ax.annotate("2500 rps sostenibles (VT y WebFlux)\nPlatform satura en 2000 rps",
                xy=(2500, 2096), xytext=(1250, 2550),
                fontsize=17, fontweight="bold", color="#FDA4AF",
                arrowprops=dict(arrowstyle="->", color="#FDA4AF", lw=2))
    ax.set_title("CPU-bound (10,000 × SHA-256): Throughput efectivo (2 vCPU)")
    ax.set_xlabel("Carga ofrecida (req/s)")
    ax.set_ylabel("Throughput exitoso (ok_rps)")
    ax.set_xlim(0, 3150)
    ax.set_ylim(0, 3150)
    ax.legend(loc="lower right")
    save_fig(fig, "cpu-throughput.png")

    # 6. CPU-bound: CFS Throttling bar chart (Slide 14)
    throttled = {"MVC Platform": [], "MVC Virtual": [], "WebFlux": []}
    for f in glob.glob(os.path.join(CPU_JSON_DIR, "*cpu-bound*cpu.json")):
        with open(f, "r", encoding="utf-8-sig") as fh:
            d = json.load(fh)
        s = d["sut"]["throttled_s"]
        name = os.path.basename(f)
        if "mvc-platform" in name:
            throttled["MVC Platform"].append(s)
        elif "mvc-virtual" in name:
            throttled["MVC Virtual"].append(s)
        elif "webflux" in name:
            throttled["WebFlux"].append(s)

    fig, ax = new_fig()
    labels = list(throttled.keys())
    means = [np.mean(throttled[k]) for k in labels]
    stds = [np.std(throttled[k], ddof=1) for k in labels]
    colors = ["#F43F5E", "#10B981", "#38BDF8"]
    bars = ax.bar(labels, means, yerr=stds, capsize=8, color=colors, width=0.52,
                  error_kw=dict(ecolor="#E2E8F0", lw=2))
    for bar, m in zip(bars, means):
        ax.text(bar.get_x() + bar.get_width() / 2, m + 10, f"{m:.1f} s",
                ha="center", va="bottom", fontsize=20, fontweight="bold", color=TEXT_COLOR)
    ax.set_title("CPU-bound: Tiempo acumulado de CFS Throttling por ejecución")
    ax.set_ylabel("Segundos throttled (cgroup cpu.stat)")
    ax.set_ylim(0, 215)
    save_fig(fig, "cpu-throttling.png")

    # 7. DB-pool: Throughput (Slide 15)
    db_df = df[df["scenario"] == "db-pool"]
    fig, ax = new_fig()
    ax.plot([0, 600], [0, 600], color="#64748B", linestyle=":", linewidth=2.2, label="Ideal (1:1)")
    plot_series(ax, db_df, "target_rps", "ok_rps", "ok_rps_ci", ["mvc-platform", "mvc-virtual", "webflux"])
    ax.axhline(500, color="#F59E0B", linestyle="--", linewidth=2.0, alpha=0.7)
    ax.annotate("Techo teórico del pool:\n10 conexiones / 20 ms = 500 rps",
                xy=(500, 500), xytext=(220, 560),
                fontsize=17, fontweight="bold", color="#FDE68A",
                arrowprops=dict(arrowstyle="->", color="#FDE68A", lw=2))
    ax.set_title("DB-pool (10 conexiones, 20 ms): Los 3 se estancan igual")
    ax.set_xlabel("Carga ofrecida (req/s)")
    ax.set_ylabel("Throughput exitoso (ok_rps)")
    ax.set_xlim(0, 840)
    ax.set_ylim(0, 640)
    ax.legend(loc="lower right")
    save_fig(fig, "db-throughput.png")

    # 8. DB-pool: Errors (Slide 16)
    fig, ax = new_fig()
    plot_series(ax, db_df, "target_rps", "err_pct", "err_pct_ci", ["mvc-platform", "mvc-virtual", "webflux"])
    ax.annotate("Solo Virtual Threads falla (0,8–1,0%):\nmiles de hilos agotan el timeout de Hikari (5 s)",
                xy=(600, 0.82), xytext=(260, 0.72),
                fontsize=17, fontweight="bold", color="#6EE7B7",
                bbox=dict(boxstyle="round,pad=0.4", facecolor="#1E293B", edgecolor="#10B981", lw=1.5),
                arrowprops=dict(arrowstyle="->", color="#6EE7B7", lw=2))
    ax.set_title("DB-pool: Errores al saturar el pool de conexiones")
    ax.set_xlabel("Carga ofrecida (req/s)")
    ax.set_ylabel("Errores (%)")
    ax.set_xlim(0, 840)
    ax.set_ylim(-0.08, 1.35)
    ax.legend(loc="upper left")
    save_fig(fig, "db-errors.png")

    # 9. SSE: Throughput (Slide 17-18)
    sse_df = df[df["scenario"] == "streaming-sse"]
    fig, ax = new_fig()
    ax.plot([0, 205], [0, 205], color="#64748B", linestyle=":", linewidth=2.2, label="Ideal (1:1)")
    plot_series(ax, sse_df, "target_rps", "ok_rps", "ok_rps_ci", ["mvc-platform", "mvc-virtual", "webflux"])
    ax.annotate("Platform (50 hilos):\nsatura a 10 streams/s\n(TTFB p95 = 27,6 s a 20/s)",
                xy=(20, 16.5), xytext=(15, 105),
                fontsize=17, fontweight="bold", color="#FDA4AF",
                arrowprops=dict(arrowstyle="->", color="#FDA4AF", lw=2))
    ax.annotate("VT y WebFlux:\n200 streams/s (≈1000 activos)\n100% completos",
                xy=(200, 200), xytext=(110, 175),
                fontsize=17, fontweight="bold", color="#6EE7B7",
                arrowprops=dict(arrowstyle="->", color="#6EE7B7", lw=2))
    ax.set_title("Streaming SSE (5 s por stream): Streams completados/s")
    ax.set_xlabel("Streams nuevos ofrecidos / s")
    ax.set_ylabel("Streams completados / s (ok_rps)")
    ax.set_xlim(0, 215)
    ax.set_ylim(0, 220)
    ax.legend(loc="lower right")
    save_fig(fig, "sse-throughput.png")

if __name__ == "__main__":
    main()
