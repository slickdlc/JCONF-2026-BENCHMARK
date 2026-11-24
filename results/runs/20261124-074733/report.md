# Benchmark report

Run set: `20261124-074733`

- git: `83d4f15` (DIRTY tree)
- runs: 1  seed: 10550
- images: mvc-virtual-bulkhead=`808137181a41fb121bb`, mvc-platform=`cf975fa1046fe06326b`, webflux=`7dcaedff79549c71fb7`, mvc-virtual=`808137181a41fb121bb`

> **WARNING**: pod restarts during: io-bound/mvc-platform/run1

Latency = successful responses only. `ok_rps` = successful req/s. Values = mean ±95% CI across runs (no CI when n=1).

## io-bound

_Theory_: Ideal latency ~300 ms (slowest downstream). mvc-platform knee ~= 50 Tomcat threads / 0.3 s ~= 166 rps.

SLO for max sustainable throughput: p99 ≤ 1000 ms, errors ≤ 1%, no dropped iterations, ok_rps ≥ 95% of offered.

| Model | Max sustainable (offered rps) | ok_rps at that step |
|:--|--:|--:|
| MVC Platform Threads | 150 | 150.0 |
| MVC Virtual Threads | 600 | 600.0 |
| MVC Virtual Threads + Bulkhead | 150 | 150.0 |
| WebFlux | 600 | 600.0 |

| Model | offered | ok_rps | p50 | p95 | p99 | err% | dropped | n |
|:--|--:|--:|--:|--:|--:|--:|--:|--:|
| MVC Platform Threads | 50 | 50.0 | 301.1 | 301.6 | 302.5 | 0.00 | 0 | 1 |
| MVC Platform Threads | 100 | 100.0 | 300.8 | 301.0 | 301.5 | 0.00 | 0 | 1 |
| MVC Platform Threads | 150 | 150.0 | 300.7 | 300.9 | 301.5 | 0.00 | 0 | 1 |
| MVC Platform Threads | 200 | 135.8 | 1865.3 | 3376.5 | 3514.5 | 21.61 | 1202 | 1 |
| MVC Platform Threads | 300 | 125.6 | 5382.1 | 9013.5 | 9029.6 | 36.86 | 4550 | 1 |
| MVC Platform Threads | 400 | 125.6 | 7548.3 | 9027.1 | 9055.7 | 37.47 | 8960 | 1 |
| MVC Platform Threads | 600 | 125.6 | 9019.3 | 9029.8 | 9033.4 | 38.88 | 17753 | 1 |
| MVC Virtual Threads | 50 | 50.0 | 301.1 | 301.6 | 302.3 | 0.00 | 0 | 1 |
| MVC Virtual Threads | 100 | 100.0 | 300.8 | 301.0 | 301.8 | 0.00 | 0 | 1 |
| MVC Virtual Threads | 150 | 150.0 | 300.7 | 300.8 | 301.3 | 0.00 | 0 | 1 |
| MVC Virtual Threads | 200 | 200.0 | 300.6 | 300.8 | 301.5 | 0.00 | 0 | 1 |
| MVC Virtual Threads | 300 | 300.0 | 300.6 | 300.8 | 301.8 | 0.00 | 0 | 1 |
| MVC Virtual Threads | 400 | 400.0 | 300.6 | 300.8 | 302.0 | 0.00 | 0 | 1 |
| MVC Virtual Threads | 600 | 600.0 | 300.6 | 300.8 | 302.3 | 0.00 | 0 | 1 |
| MVC Virtual Threads + Bulkhead | 50 | 50.0 | 301.1 | 301.6 | 302.1 | 0.00 | 0 | 1 |
| MVC Virtual Threads + Bulkhead | 100 | 100.0 | 300.8 | 301.0 | 301.5 | 0.00 | 0 | 1 |
| MVC Virtual Threads + Bulkhead | 150 | 150.0 | 300.7 | 300.9 | 301.4 | 0.00 | 0 | 1 |
| MVC Virtual Threads + Bulkhead | 200 | 170.0 | 1269.5 | 1295.3 | 1299.6 | 13.62 | 145 | 1 |
| MVC Virtual Threads + Bulkhead | 300 | 170.0 | 1284.0 | 1296.6 | 1300.0 | 42.47 | 202 | 1 |
| MVC Virtual Threads + Bulkhead | 400 | 170.0 | 1283.2 | 1297.0 | 1300.1 | 56.90 | 251 | 1 |
| MVC Virtual Threads + Bulkhead | 600 | 170.0 | 1284.6 | 1299.3 | 1300.7 | 71.29 | 355 | 1 |
| WebFlux | 50 | 50.0 | 300.9 | 301.3 | 301.8 | 0.00 | 0 | 1 |
| WebFlux | 100 | 100.0 | 300.7 | 300.9 | 301.3 | 0.00 | 0 | 1 |
| WebFlux | 150 | 150.0 | 300.6 | 300.7 | 301.1 | 0.00 | 0 | 1 |
| WebFlux | 200 | 200.0 | 300.5 | 300.7 | 301.1 | 0.00 | 0 | 1 |
| WebFlux | 300 | 300.0 | 300.5 | 300.6 | 301.1 | 0.00 | 0 | 1 |
| WebFlux | 400 | 400.0 | 300.5 | 300.6 | 301.4 | 0.00 | 0 | 1 |
| WebFlux | 600 | 600.0 | 300.5 | 300.7 | 302.3 | 0.00 | 0 | 1 |

Resource usage over the whole scenario (cgroup cpu.stat) — shows where the bottleneck was:

| execution | SUT cores | SUT throttled (s) | Postgres cores | WireMock cores |
|:--|--:|--:|--:|--:|
| io-bound-mvc-platform-run1 | 0.001 | 0.709 | 0.015 | 0.047 |
| io-bound-mvc-virtual-bulkhead-run1 | 0.159 | 0 | 0.015 | 0.061 |
| io-bound-mvc-virtual-run1 | 0.193 | 0 | 0.015 | 0.098 |
| io-bound-webflux-run1 | 0.098 | 0 | 0.015 | 0.082 |

