# Benchmark report

Run set: `20261124-090229`

- git: `ce2a108`
- runs: 3  seed: 136072
- images: webflux=`7dcaedff79549c71fb7`, mvc-platform=`cf975fa1046fe06326b`, mvc-virtual-bulkhead=`808137181a41fb121bb`, mvc-virtual=`808137181a41fb121bb`

> **Excluded steps**: the SUT restarted (or k6 failed) before these steps finished; they are NOT used in any number below. Steps completed before the restart are kept.
>
> - `db-pool-mvc-platform-run1` (20261124-090229, pod restart): steps 600, 800
> - `db-pool-mvc-platform-run2` (20261124-090229, pod restart): steps 600, 800
> - `db-pool-mvc-platform-run3` (20261124-090229, pod restart): steps 600, 800
> - `db-pool-mvc-virtual-run1` (20261124-090229, pod restart): steps 600, 800
> - `db-pool-mvc-virtual-run2` (20261124-090229, pod restart): steps 600, 800
> - `db-pool-mvc-virtual-run3` (20261124-090229, pod restart): steps 600, 800
> - `db-pool-webflux-run1` (20261124-090229, pod restart): steps 600, 800
> - `db-pool-webflux-run2` (20261124-090229, pod restart): steps 600, 800
> - `db-pool-webflux-run3` (20261124-090229, pod restart): steps 600, 800
> - `io-bound-mvc-platform-run1` (20261124-090229, pod restart): steps 200, 300, 400, 600
> - `io-bound-mvc-platform-run2` (20261124-090229, pod restart): steps 200, 300, 400, 600
> - `io-bound-mvc-platform-run3` (20261124-090229, pod restart): steps 200, 300, 400, 600

Latency = successful responses only. `ok_rps` = successful req/s. `SUT cores` = mean process CPU during the steady part of the step (limit 2). Values = mean ±95% CI across VALID runs (no CI when n=1). `slo` = runs meeting the SLO / valid runs.

## cpu-bound

_Theory_: Bounded by 2 vCPU. All models should plateau at the same CPU-limited rps; differences = per-request overhead.

SLO per run: p99 ≤ 500 ms, errors ≤ 1%, dropped ≤ 0.1% of offered, ok_rps ≥ 95% of offered. A step is sustainable when a majority of runs meet it.

| Model | Max sustainable (offered) | ok_rps at that step | SUT cores at that step |
|:--|--:|--:|--:|
| MVC Platform Threads | ≥ 600 (no knee yet) | 600.0 | 0.43 ±0.04 |
| MVC Virtual Threads | ≥ 600 (no knee yet) | 600.0 | 0.43 ±0.08 |
| WebFlux | ≥ 600 (no knee yet) | 600.0 | 0.44 ±0.05 |

| Model | offered | ok_rps | p50 | p95 | p99 | err% | dropped | SUT cores | slo | n |
|:--|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| MVC Platform Threads | 100 | 100.0 ±0.0 | 1.0 ±0.1 | 1.2 ±0.1 | 1.4 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.13 ±0.01 | 3/3 | 3 |
| MVC Platform Threads | 200 | 200.0 ±0.0 | 0.9 ±0.1 | 1.0 ±0.1 | 1.3 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.18 ±0.03 | 3/3 | 3 |
| MVC Platform Threads | 300 | 300.0 ±0.0 | 0.8 ±0.1 | 1.0 ±0.1 | 1.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.22 ±0.03 | 3/3 | 3 |
| MVC Platform Threads | 400 | 400.0 ±0.0 | 0.8 ±0.1 | 1.0 ±0.1 | 1.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.29 ±0.05 | 3/3 | 3 |
| MVC Platform Threads | 500 | 500.0 ±0.1 | 0.8 ±0.0 | 1.0 ±0.0 | 1.2 ±0.0 | 0.00 ±0.00 | 0 ±0 | 0.36 ±0.05 | 3/3 | 3 |
| MVC Platform Threads | 600 | 600.0 ±0.1 | 0.8 ±0.0 | 1.0 ±0.0 | 1.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.43 ±0.04 | 3/3 | 3 |
| MVC Virtual Threads | 100 | 100.0 ±0.0 | 1.0 ±0.0 | 1.2 ±0.1 | 1.4 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.17 ±0.17 | 3/3 | 3 |
| MVC Virtual Threads | 200 | 199.7 ±1.3 | 0.9 ±0.0 | 1.0 ±0.1 | 1.3 ±0.1 | 0.00 ±0.00 | 13 ±57 | 0.25 ±0.24 | 2/3 | 3 |
| MVC Virtual Threads | 300 | 300.0 ±0.0 | 0.9 ±0.1 | 1.0 ±0.0 | 1.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.28 ±0.20 | 3/3 | 3 |
| MVC Virtual Threads | 400 | 400.0 ±0.0 | 0.8 ±0.0 | 1.0 ±0.0 | 1.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.29 ±0.05 | 3/3 | 3 |
| MVC Virtual Threads | 500 | 500.0 ±0.0 | 0.8 ±0.0 | 1.0 ±0.1 | 1.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.36 ±0.06 | 3/3 | 3 |
| MVC Virtual Threads | 600 | 600.0 ±0.0 | 0.8 ±0.0 | 1.0 ±0.0 | 1.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.43 ±0.08 | 3/3 | 3 |
| WebFlux | 100 | 100.0 ±0.0 | 1.0 ±0.0 | 1.3 ±0.0 | 1.4 ±0.0 | 0.00 ±0.00 | 0 ±0 | 0.13 ±0.01 | 3/3 | 3 |
| WebFlux | 200 | 200.0 ±0.0 | 0.9 ±0.0 | 1.1 ±0.0 | 1.3 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.18 ±0.03 | 3/3 | 3 |
| WebFlux | 300 | 300.0 ±0.0 | 0.9 ±0.0 | 1.0 ±0.0 | 1.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.23 ±0.03 | 3/3 | 3 |
| WebFlux | 400 | 400.0 ±0.0 | 0.9 ±0.0 | 1.0 ±0.0 | 1.2 ±0.0 | 0.00 ±0.00 | 0 ±0 | 0.31 ±0.03 | 3/3 | 3 |
| WebFlux | 500 | 500.0 ±0.0 | 0.9 ±0.0 | 1.0 ±0.1 | 1.2 ±0.0 | 0.00 ±0.00 | 0 ±0 | 0.38 ±0.04 | 3/3 | 3 |
| WebFlux | 600 | 600.0 ±0.0 | 0.9 ±0.0 | 1.0 ±0.1 | 1.3 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.44 ±0.05 | 3/3 | 3 |

<details><summary>cgroup cpu.stat over the whole execution (this run set only; invalid if the container restarted)</summary>

| execution | SUT cores | SUT throttled (s) | Postgres cores | WireMock cores |
|:--|--:|--:|--:|--:|
| cpu-bound-mvc-platform-run1 | 0.222 | 0 | 0.015 | 0.001 |
| cpu-bound-mvc-platform-run2 | 0.223 | 0.075 | 0.014 | 0.001 |
| cpu-bound-mvc-platform-run3 | 0.217 | 0 | 0.015 | 0.001 |
| cpu-bound-mvc-virtual-run1 | 0.337 | 0.749 | 0.014 | 0.057 |
| cpu-bound-mvc-virtual-run2 | 0.222 | 0 | 0.015 | 0.001 |
| cpu-bound-mvc-virtual-run3 | 0.222 | 0 | 0.014 | 0.001 |
| cpu-bound-webflux-run1 | 0.234 | 0.168 | 0.015 | 0.001 |
| cpu-bound-webflux-run2 | 0.23 | 0 | 0.015 | 0.001 |
| cpu-bound-webflux-run3 | 0.234 | 0.019 | 0.014 | 0.001 |

</details>

## db-pool

_Theory_: Pool = 10 connections, 20 ms pg_sleep per query -> theoretical max ~= 500 rps for EVERY model.

SLO per run: p99 ≤ 250 ms, errors ≤ 1%, dropped ≤ 0.1% of offered, ok_rps ≥ 95% of offered. A step is sustainable when a majority of runs meet it.

| Model | Max sustainable (offered) | ok_rps at that step | SUT cores at that step |
|:--|--:|--:|--:|
| MVC Platform Threads | 400 | 400.0 | 0.06 ±0.01 |
| MVC Virtual Threads | 400 | 400.0 | 0.08 ±0.01 |
| WebFlux | 400 | 400.0 | 0.13 ±0.02 |

| Model | offered | ok_rps | p50 | p95 | p99 | err% | dropped | SUT cores | slo | n |
|:--|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| MVC Platform Threads | 100 | 100.0 ±0.0 | 20.8 ±0.0 | 21.0 ±0.0 | 21.2 ±0.2 | 0.00 ±0.00 | 0 ±0 | 0.13 ±0.02 | 3/3 | 3 |
| MVC Platform Threads | 200 | 200.0 ±0.0 | 20.5 ±0.0 | 20.7 ±0.0 | 21.1 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.12 ±0.01 | 3/3 | 3 |
| MVC Platform Threads | 300 | 300.0 ±0.0 | 20.4 ±0.0 | 20.5 ±0.0 | 21.2 ±0.4 | 0.00 ±0.00 | 0 ±0 | 0.07 ±0.01 | 3/3 | 3 |
| MVC Platform Threads | 400 | 400.0 ±0.0 | 20.4 ±0.0 | 20.5 ±0.0 | 21.3 ±0.3 | 0.00 ±0.00 | 0 ±0 | 0.06 ±0.01 | 3/3 | 3 |
| MVC Platform Threads | 500 | 497.0 ±0.1 | 183.0 ±21.7 | 335.9 ±5.3 | 406.6 ±10.4 | 0.00 ±0.00 | 137 ±8 | 0.10 ±0.01 | 0/3 | 3 |
| MVC Platform Threads | 600 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| MVC Platform Threads | 800 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| MVC Virtual Threads | 100 | 100.0 ±0.0 | 20.8 ±0.0 | 21.0 ±0.0 | 21.2 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.14 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 200 | 200.0 ±0.0 | 20.5 ±0.0 | 20.7 ±0.0 | 21.1 ±0.6 | 0.00 ±0.00 | 0 ±0 | 0.11 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 300 | 300.0 ±0.0 | 20.4 ±0.0 | 20.5 ±0.0 | 21.1 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.07 ±0.00 | 3/3 | 3 |
| MVC Virtual Threads | 400 | 400.0 ±0.0 | 20.4 ±0.0 | 20.5 ±0.0 | 21.6 ±0.3 | 0.00 ±0.00 | 0 ±0 | 0.08 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 500 | 496.5 ±0.1 | 208.0 ±8.0 | 365.7 ±16.5 | 398.3 ±28.0 | 0.00 ±0.00 | 156 ±2 | 0.11 ±0.01 | 0/3 | 3 |
| MVC Virtual Threads | 600 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| MVC Virtual Threads | 800 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| WebFlux | 100 | 100.0 ±0.0 | 20.9 ±0.0 | 21.2 ±0.0 | 21.5 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.18 ±0.01 | 3/3 | 3 |
| WebFlux | 200 | 200.0 ±0.0 | 20.6 ±0.0 | 20.8 ±0.0 | 21.2 ±0.3 | 0.00 ±0.00 | 0 ±0 | 0.16 ±0.01 | 3/3 | 3 |
| WebFlux | 300 | 300.0 ±0.0 | 20.6 ±0.0 | 20.7 ±0.0 | 21.5 ±0.2 | 0.00 ±0.00 | 0 ±0 | 0.12 ±0.02 | 3/3 | 3 |
| WebFlux | 400 | 400.0 ±0.0 | 20.5 ±0.0 | 20.7 ±0.0 | 21.5 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.13 ±0.02 | 3/3 | 3 |
| WebFlux | 500 | 494.8 ±0.3 | 293.0 ±37.7 | 509.9 ±27.4 | 531.3 ±36.8 | 0.00 ±0.00 | 234 ±14 | 0.16 ±0.02 | 0/3 | 3 |
| WebFlux | 600 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| WebFlux | 800 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |

<details><summary>cgroup cpu.stat over the whole execution (this run set only; invalid if the container restarted)</summary>

| execution | SUT cores | SUT throttled (s) | Postgres cores | WireMock cores |
|:--|--:|--:|--:|--:|
| db-pool-mvc-platform-run1 | 0.008 | 2.326 | 0.032 | 0.001 |
| db-pool-mvc-platform-run2 | 0.008 | 1.188 | 0.032 | 0.001 |
| db-pool-mvc-platform-run3 | 0.006 | 0.635 | 0.031 | 0.001 |
| db-pool-mvc-virtual-run1 | 0 | 0.893 | 0.032 | 0.001 |
| db-pool-mvc-virtual-run2 | 0 | 0.149 | 0.032 | 0.001 |
| db-pool-mvc-virtual-run3 | 0 | -0.281 | 0.031 | 0.001 |
| db-pool-webflux-run1 | 0 | 0.237 | 0.033 | 0.001 |
| db-pool-webflux-run2 | -0.001 | -0.692 | 0.032 | 0.001 |
| db-pool-webflux-run3 | 0 | -0.291 | 0.032 | 0.001 |

</details>

## io-bound

_Theory_: Ideal latency ~300 ms (slowest downstream). mvc-platform knee ~= 50 Tomcat threads / 0.3 s ~= 166 rps.

SLO per run: p99 ≤ 1000 ms, errors ≤ 1%, dropped ≤ 0.1% of offered, ok_rps ≥ 95% of offered. A step is sustainable when a majority of runs meet it.

| Model | Max sustainable (offered) | ok_rps at that step | SUT cores at that step |
|:--|--:|--:|--:|
| MVC Platform Threads | ≥ 150 (higher steps excluded) | 150.0 | 0.16 ±0.02 |
| MVC Virtual Threads | ≥ 600 (no knee yet) | 600.0 | 0.44 ±0.02 |
| MVC Virtual Threads + Bulkhead | 150 | 150.0 | 0.16 ±0.03 |
| WebFlux | ≥ 600 (no knee yet) | 600.0 | 0.17 ±0.02 |

| Model | offered | ok_rps | p50 | p95 | p99 | err% | dropped | SUT cores | slo | n |
|:--|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| MVC Platform Threads | 50 | 50.0 ±0.0 | 301.1 ±0.0 | 301.6 ±0.1 | 302.5 ±0.3 | 0.00 ±0.00 | 0 ±0 | 0.16 ±0.01 | 3/3 | 3 |
| MVC Platform Threads | 100 | 100.0 ±0.0 | 300.8 ±0.0 | 301.0 ±0.1 | 301.6 ±0.2 | 0.00 ±0.00 | 0 ±0 | 0.13 ±0.01 | 3/3 | 3 |
| MVC Platform Threads | 150 | 150.0 ±0.0 | 300.7 ±0.0 | 300.9 ±0.0 | 301.5 ±0.3 | 0.00 ±0.00 | 0 ±0 | 0.16 ±0.02 | 3/3 | 3 |
| MVC Platform Threads | 200 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| MVC Platform Threads | 300 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| MVC Platform Threads | 400 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| MVC Platform Threads | 600 | - | - | - | - | - | - | - | - | 0 (+3 excl.) |
| MVC Virtual Threads | 50 | 50.0 ±0.0 | 301.1 ±0.1 | 301.6 ±0.1 | 302.6 ±0.7 | 0.00 ±0.00 | 0 ±0 | 0.17 ±0.02 | 3/3 | 3 |
| MVC Virtual Threads | 100 | 100.0 ±0.0 | 300.8 ±0.0 | 301.0 ±0.0 | 301.6 ±0.2 | 0.00 ±0.00 | 0 ±0 | 0.14 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 150 | 150.0 ±0.0 | 300.7 ±0.0 | 300.8 ±0.1 | 301.4 ±0.2 | 0.00 ±0.00 | 0 ±0 | 0.15 ±0.03 | 3/3 | 3 |
| MVC Virtual Threads | 200 | 200.0 ±0.0 | 300.7 ±0.0 | 300.8 ±0.1 | 301.7 ±0.9 | 0.00 ±0.00 | 0 ±0 | 0.16 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 300 | 300.0 ±0.0 | 300.6 ±0.0 | 300.8 ±0.1 | 301.9 ±0.7 | 0.00 ±0.00 | 0 ±0 | 0.23 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 400 | 400.0 ±0.0 | 300.6 ±0.0 | 300.8 ±0.0 | 302.0 ±0.4 | 0.00 ±0.00 | 0 ±0 | 0.30 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 600 | 600.0 ±0.0 | 300.6 ±0.0 | 300.8 ±0.0 | 302.3 ±0.3 | 0.00 ±0.00 | 0 ±0 | 0.44 ±0.02 | 3/3 | 3 |
| MVC Virtual Threads + Bulkhead | 50 | 50.0 ±0.0 | 301.1 ±0.0 | 301.6 ±0.7 | 302.3 ±0.4 | 0.00 ±0.00 | 0 ±0 | 0.18 ±0.09 | 2/2 | 2 |
| MVC Virtual Threads + Bulkhead | 100 | 100.0 ±0.0 | 300.8 ±0.0 | 301.0 ±0.1 | 301.6 ±2.4 | 0.00 ±0.00 | 0 ±0 | 0.14 ±0.01 | 2/2 | 2 |
| MVC Virtual Threads + Bulkhead | 150 | 150.0 ±0.0 | 300.7 ±0.0 | 300.9 ±0.0 | 301.4 ±0.8 | 0.00 ±0.00 | 0 ±0 | 0.16 ±0.03 | 2/2 | 2 |
| MVC Virtual Threads + Bulkhead | 200 | 170.0 ±0.4 | 1266.6 ±12.3 | 1295.9 ±7.7 | 1299.6 ±1.7 | 13.63 ±0.40 | 144 ±13 | 0.25 ±0.06 | 0/2 | 2 |
| MVC Virtual Threads + Bulkhead | 300 | 170.0 ±0.0 | 1282.7 ±6.8 | 1295.2 ±9.3 | 1299.5 ±4.1 | 42.52 ±0.03 | 192 ±6 | 0.22 ±0.01 | 0/2 | 2 |
| MVC Virtual Threads + Bulkhead | 400 | 170.0 ±0.4 | 1279.4 ±63.5 | 1297.1 ±21.9 | 1300.3 ±2.0 | 56.91 ±0.05 | 242 ±19 | 0.21 ±0.02 | 0/2 | 2 |
| MVC Virtual Threads + Bulkhead | 600 | 170.0 ±0.0 | 1281.3 ±3.9 | 1297.6 ±1.6 | 1300.4 ±0.9 | 71.28 ±0.32 | 366 ±299 | 0.25 ±0.05 | 0/2 | 2 |
| WebFlux | 50 | 50.0 ±0.0 | 300.9 ±0.0 | 301.3 ±0.0 | 301.8 ±0.4 | 0.00 ±0.00 | 0 ±0 | 0.14 ±0.02 | 3/3 | 3 |
| WebFlux | 100 | 100.0 ±0.0 | 300.7 ±0.0 | 300.9 ±0.0 | 301.2 ±0.2 | 0.00 ±0.00 | 0 ±0 | 0.08 ±0.01 | 3/3 | 3 |
| WebFlux | 150 | 150.0 ±0.0 | 300.6 ±0.0 | 300.7 ±0.1 | 301.0 ±0.3 | 0.00 ±0.00 | 0 ±0 | 0.07 ±0.01 | 3/3 | 3 |
| WebFlux | 200 | 200.0 ±0.0 | 300.5 ±0.0 | 300.7 ±0.0 | 301.0 ±0.1 | 0.00 ±0.00 | 0 ±0 | 0.07 ±0.01 | 3/3 | 3 |
| WebFlux | 300 | 300.0 ±0.0 | 300.5 ±0.0 | 300.7 ±0.0 | 301.3 ±0.0 | 0.00 ±0.00 | 0 ±0 | 0.09 ±0.01 | 3/3 | 3 |
| WebFlux | 400 | 400.0 ±0.0 | 300.5 ±0.0 | 300.6 ±0.1 | 301.4 ±0.0 | 0.00 ±0.00 | 0 ±0 | 0.12 ±0.01 | 3/3 | 3 |
| WebFlux | 600 | 600.0 ±0.0 | 300.5 ±0.0 | 300.7 ±0.0 | 302.6 ±1.0 | 0.00 ±0.00 | 0 ±0 | 0.17 ±0.02 | 3/3 | 3 |

<details><summary>cgroup cpu.stat over the whole execution (this run set only; invalid if the container restarted)</summary>

| execution | SUT cores | SUT throttled (s) | Postgres cores | WireMock cores |
|:--|--:|--:|--:|--:|
| io-bound-mvc-platform-run1 | 0.001 | -0.463 | 0.015 | 0.046 |
| io-bound-mvc-platform-run2 | 0.002 | -1.315 | 0.015 | 0.044 |
| io-bound-mvc-platform-run3 | 0.022 | 1.23 | 0.015 | 0.047 |
| io-bound-mvc-virtual-bulkhead-run2 | 0.165 | 0 | 0.015 | 0.055 |
| io-bound-mvc-virtual-bulkhead-run3 | 0.168 | 0 | 0.015 | 0.053 |
| io-bound-mvc-virtual-run1 | 0.197 | 0.003 | 0.015 | 0.098 |
| io-bound-mvc-virtual-run2 | 0.196 | 0 | 0.015 | 0.097 |
| io-bound-mvc-virtual-run3 | 0.194 | 0 | 0.014 | 0.089 |
| io-bound-webflux-run1 | 0.1 | 0 | 0.015 | 0.082 |
| io-bound-webflux-run2 | 0.099 | 0 | 0.015 | 0.08 |
| io-bound-webflux-run3 | 0.099 | 0 | 0.015 | 0.077 |

</details>

## streaming-sse

_Theory_: 200 events x 25 ms = 5 s per stream. mvc-platform producer pool = 50 threads -> ~10 new streams/s; above that, streams queue.

SLO per run: p99 ≤ 6000 ms, errors ≤ 1%, dropped ≤ 0.1% of offered, ok_rps ≥ 95% of offered. A step is sustainable when a majority of runs meet it.

| Model | Max sustainable (offered) | ok_rps at that step | SUT cores at that step |
|:--|--:|--:|--:|
| MVC Platform Threads | 10 | 10.0 | 0.05 ±0.01 |
| MVC Virtual Threads | ≥ 80 (no knee yet) | 80.0 | 0.31 ±0.06 |
| WebFlux | ≥ 80 (no knee yet) | 80.0 | 0.28 ±0.02 |

| Model | offered | ok_rps | p50 | p95 | p99 | err% | dropped | complete% | ttfb p95 | SUT cores | slo | n |
|:--|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|--:|
| MVC Platform Threads | 5 | 5.0 ±0.0 | 5016.7 ±0.3 | 5018.0 ±0.2 | 5019.4 ±1.6 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 26.6 ±0.1 | 0.04 ±0.01 | 3/3 | 3 |
| MVC Platform Threads | 10 | 10.0 ±0.0 | 5080.5 ±6.8 | 5177.4 ±31.3 | 5188.4 ±38.9 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 183.3 ±32.0 | 0.05 ±0.01 | 3/3 | 3 |
| MVC Platform Threads | 20 | 16.5 ±0.0 | 20940.9 ±4.6 | 32638.9 ±34.9 | 33587.3 ±32.8 | 0.00 ±0.00 | 158 ±0 | 100.0 ±0.0 | 27620.2 ±7.0 | 0.05 ±0.01 | 0/3 | 3 |
| MVC Platform Threads | 40 | 28.5 ±0.1 | 35232.5 ±26.7 | 35930.3 ±29.1 | 35982.4 ±27.3 | 0.13 ±0.22 | 518 ±0 | 34.6 ±0.0 | 34264.0 ±37.0 | 0.07 ±0.01 | 0/3 | 3 |
| MVC Platform Threads | 80 | 36.5 ±0.8 | 35383.7 ±69.6 | 35939.9 ±18.0 | 35990.3 ±2.8 | 14.44 ±1.81 | 1680 ±0 | 19.2 ±1.5 | 35237.3 ±35.4 | 0.11 ±0.02 | 0/3 | 3 |
| MVC Virtual Threads | 5 | 5.0 ±0.0 | 5017.8 ±0.1 | 5039.8 ±4.2 | 5049.5 ±15.6 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 26.6 ±0.1 | 0.05 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 10 | 10.0 ±0.0 | 5016.4 ±0.2 | 5028.3 ±8.9 | 5039.4 ±19.1 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 26.0 ±0.2 | 0.06 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 20 | 20.0 ±0.0 | 5015.9 ±0.1 | 5031.3 ±15.4 | 5042.1 ±7.1 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 25.6 ±0.0 | 0.06 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 40 | 40.0 ±0.0 | 5015.6 ±0.1 | 5038.7 ±2.7 | 5043.4 ±6.2 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 25.5 ±0.1 | 0.11 ±0.01 | 3/3 | 3 |
| MVC Virtual Threads | 80 | 80.0 ±0.0 | 5015.8 ±0.3 | 5037.5 ±1.5 | 5044.9 ±4.2 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 25.4 ±0.0 | 0.31 ±0.06 | 3/3 | 3 |
| WebFlux | 5 | 5.0 ±0.0 | 5015.3 ±0.5 | 5016.6 ±0.5 | 5017.5 ±0.8 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 27.0 ±0.6 | 0.04 ±0.00 | 3/3 | 3 |
| WebFlux | 10 | 10.0 ±0.0 | 5014.3 ±0.4 | 5034.1 ±26.0 | 5042.6 ±11.1 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 26.5 ±0.1 | 0.05 ±0.01 | 3/3 | 3 |
| WebFlux | 20 | 20.0 ±0.0 | 5013.6 ±0.3 | 5035.5 ±13.4 | 5041.1 ±13.4 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 25.8 ±0.0 | 0.08 ±0.03 | 3/3 | 3 |
| WebFlux | 40 | 40.0 ±0.0 | 5013.5 ±0.2 | 5036.5 ±11.0 | 5040.6 ±12.1 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 25.6 ±0.0 | 0.09 ±0.01 | 3/3 | 3 |
| WebFlux | 80 | 80.0 ±0.0 | 5020.7 ±5.1 | 5039.8 ±8.9 | 5044.5 ±10.9 | 0.00 ±0.00 | 0 ±0 | 100.0 ±0.0 | 25.5 ±0.0 | 0.28 ±0.02 | 3/3 | 3 |

<details><summary>cgroup cpu.stat over the whole execution (this run set only; invalid if the container restarted)</summary>

| execution | SUT cores | SUT throttled (s) | Postgres cores | WireMock cores |
|:--|--:|--:|--:|--:|
| streaming-sse-mvc-platform-run1 | 0.051 | 0 | 0.014 | 0.001 |
| streaming-sse-mvc-platform-run2 | 0.05 | 0 | 0.015 | 0.001 |
| streaming-sse-mvc-platform-run3 | 0.053 | 0 | 0.014 | 0.001 |
| streaming-sse-mvc-virtual-run1 | 0.074 | 0 | 0.014 | 0.001 |
| streaming-sse-mvc-virtual-run2 | 0.075 | 0 | 0.014 | 0.001 |
| streaming-sse-mvc-virtual-run3 | 0.076 | 0 | 0.014 | 0.001 |
| streaming-sse-webflux-run1 | 0.074 | 0 | 0.014 | 0.001 |
| streaming-sse-webflux-run2 | 0.071 | 0 | 0.014 | 0.001 |
| streaming-sse-webflux-run3 | 0.074 | 0 | 0.014 | 0.001 |

</details>

