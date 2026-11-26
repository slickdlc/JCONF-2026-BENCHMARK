# Plan de slides — "¿Todavía necesitas programación reactiva? Virtual Threads vs WebFlux en Spring Boot, con datos reales"

**Fuente de todos los números:** `results/runs/20261125-014530/report.md`. Es el informe combinado de 3 ejecuciones: `20261124-090229` (base), `20261124-222519` y `20261125-014530`. Hay 3 repeticiones por escalón y los valores son media ± IC 95 %.
**Duración supuesta:** 40 min (unos 30 de contenido, 5 de demo y 5 de preguntas), 24 slides. Para 25 min, ver la versión corta al final.

**Mensaje central (una frase):**
> Para servicios REST/CRUD, los hilos virtuales dan la escalabilidad de WebFlux con código imperativo. WebFlux sigue ganando en eficiencia de CPU, y ningún modelo de concurrencia mueve un cuello de botella que está fuera de la JVM.

---

## Bloque 1 — Gancho y contexto (≈ 4 min)

| # | Slide | Contenido | Visual |
|:-:|:--|:--|:--|
| 1 | Título | Título, nombre, CNCF, fecha | — |
| 2 | La pregunta | "Spring Boot 4 + Java 25: ¿sigo necesitando Mono/Flux?". Encuesta a mano alzada: ¿quién usa WebFlux en producción? ¿Quién lo eligió por rendimiento? | Una sola frase grande |
| 3 | Los 3 contendientes | MVC + 50 hilos de plataforma / MVC + hilos virtuales (`spring.threads.virtual.enabled=true`) / WebFlux + Netty + R2DBC. El mismo endpoint en los tres | 3 columnas con el código de `/api/aggregate`: `CompletableFuture` frente a `Mono.zip` |
| 4 | Lo que cambió en Java 25 | JEP 491: `synchronized` ya no fija (*pin*) el hilo virtual. JEP 506: ScopedValue final. Sin `--enable-preview` | Línea de tiempo JDK 21 → 24 → 25 |

## Bloque 2 — Metodología: por qué creer estos números (≈ 4 min)

| # | Slide | Contenido | Visual |
|:-:|:--|:--|:--|
| 5 | El laboratorio | GKE con 2 nodos `c4-standard-4`. La app va sola en su nodo, con **2 vCPU Guaranteed** y el mismo `JAVA_OPTS` en las 3 variantes. k6, WireMock y Postgres van en otro nodo. Las imágenes se fijan por digest `@sha256` | Diagrama de arquitectura del README, simplificado |
| 6 | Cómo se mide | Modelo **abierto** (`constant-arrival-rate`): la carga ofrecida no baja cuando la app se frena, así que no hay *coordinated omission*. Escalones fijos, 3 repeticiones en orden aleatorio, pod nuevo en cada ejecución, latencia solo de respuestas OK, IC 95 % | Esquema de escalones (escalera) |
| 7 | "Mi primer benchmark mentía" | 3 errores reales que corregimos: (1) WireMock era el cuello de botella, a ≈ 32 rps en v1; (2) la liveness probe en `/actuator/health` **reiniciaba el pod** a mitad de las pruebas de saturación; (3) promediar la CPU de todo el escenario ocultaba la saturación. Tras corregirlo: **0 reinicios en 36 ejecuciones** | Antes/después: "12 ejecuciones invalidadas → 0" |

> El slide 7 es el que más conecta con un público CNCF: muestra cómo un detalle de Kubernetes (las probes) distorsiona un benchmark de JVM. Está apoyado en datos reales.

## Bloque 3 — Resultados (≈ 16 min, el núcleo)

Estructura repetida en cada escenario: **hipótesis → gráfico → número clave → lección**.

### 3.1 I/O-bound: fan-out a 3 servicios (100/200/300 ms)

| # | Slide | Contenido | Número clave |
|:-:|:--|:--|:--|
| 8 | Hipótesis | Con 50 hilos de Tomcat y peticiones de 0,3 s, el límite teórico es 50 / 0,3 ≈ **166 rps** | — |
| 9 | Throughput | Hilos de plataforma se estanca en **≈ 199 rps**. Hilos virtuales y WebFlux siguen la diagonal **hasta 1000 rps sin saturarse** (1200 con n = 1) | Plataforma: máximo sostenible **150 rps** |
| 10 | Latencia: la cola invisible | A 300 rps, hilos de plataforma da **0 % de errores** pero p99 de **9,0 s**: las peticiones esperan en cola en vez de fallar. Hilos virtuales y WebFlux: p99 de 302 ms | p99 9023 ms frente a 302 ms |
| 11 | ⭐ La diferencia real: CPU | Misma latencia, distinta factura: a 1000 rps, **hilos virtuales 0,86 cores frente a WebFlux 0,25 (3,4×)**; a 600 rps, 0,44 frente a 0,17 (2,6×) | **3,4× más CPU** con hilos virtuales |
| 12 | Hilos virtuales sin freno + bulkhead | Un `Semaphore(50)` limita a **170 rps** y descarta el resto (13,6 % de errores a 200 rps, 71 % a 600). Protege al downstream, pero la latencia de las peticiones OK sube a **1,3 s**, por el `acquire-timeout` de 1 s | Mensaje: el bulkhead es necesario, pero con un timeout de espera corto |

### 3.2 CPU-bound: 10.000 × SHA-256 por petición

| # | Slide | Contenido | Número clave |
|:-:|:--|:--|:--|
| 13 | Ningún modelo crea CPU | Los 3 escalan igual hasta 2000 rps con la misma CPU por petición (≈ 0,7 ms). Saturación a 2 vCPU: hilos virtuales y WebFlux sostienen **2500 rps**; hilos de plataforma **2000** | A 2500 rps, p99: plataforma 698 ms · VT 61 ms · WebFlux 28 ms |
| 14 | ¿Por qué pierde plataforma? | Con 50 hilos de Tomcat sobre 2 vCPU hay más cambios de contexto, y aparece *throttling* de CFS: **unos 170 s por ejecución** frente a 1–12 s del resto. *Presentarlo como hipótesis con evidencia, no como causa demostrada* | Gráfico de throttling |

### 3.3 DB-pool: 10 conexiones, 20 ms por consulta

| # | Slide | Contenido | Número clave |
|:-:|:--|:--|:--|
| 15 | El embudo | Límite teórico: 10 / 0,02 = 500 rps. **Los 3 se estancan en el mismo sitio**: 400 rps sostenibles y meseta de unos 520. Por encima, p99 de **≈ 3 s** en los tres | Las 3 curvas superpuestas |
| 16 | Más hilos ≠ más base de datos | Hilos virtuales es el único con errores al saturarse (0,8–1 %): miles de hilos esperando en `HikariPool.getConnection()` agotan el timeout de 5 s. **Lección: dimensiona el pool o pon un bulkhead delante** | 0 % frente a 1 % de errores |

### 3.4 Streaming SSE: streams de 5 s (200 eventos × 25 ms)

| # | Slide | Contenido | Número clave |
|:-:|:--|:--|:--|
| 17 | Un hilo por stream | Hilos de plataforma (50 productores) aguanta **10 streams nuevos/s**. A 20/s, el primer byte tarda **27,6 s**; a 80/s, solo el **19 %** de los streams se completa | TTFB 27,6 s |
| 18 | Hilos virtuales = WebFlux | Hasta **200 streams nuevos/s (≈ 1000 abiertos a la vez)**: p99 de ≈ 5,05 s, **100 % completos**, CPU de 0,67 frente a 0,59 cores. Empate técnico | 1000 streams, 100 % completos |
| 19 | Lo que NO medimos | k6 lee los streams a toda velocidad, así que la ***backpressure* con clientes lentos no se midió**. Ahí WebFlux tiene operadores (`request(n)`, buffer/drop/sample) y MVC solo bloqueo implícito. Es honesto decirlo | Icono "no medido" |


## Bloque 4 — Demo en vivo (≈ 5 min)

| # | Slide | Contenido |
|:-:|:--|:--|
| 20 | Demo: pinning en JDK 25 | `GET /api/demo/pinning?mode=synchronized&threads=64&sleepMs=200` → **wallMs ≈ 218** frente a **6400** si hubiera *pinning* (2 carriers). Luego `/api/demo/threadlocal` (coste de memoria a escala Loom) y `/api/demo/scopedvalue` (la alternativa final en JDK 25) |

> **Plan B obligatorio:** grabar la demo o hacer capturas, por si falla la red o el clúster ya está destruido. Se puede ejecutar en local: `docker compose --profile mvc-virtual up -d` y `curl localhost:8082/api/demo/pinning?...`.

## Bloque 5 — Decisión y cierre (≈ 4 min)

| # | Slide | Contenido |
|:-:|:--|:--|
| 21 | Resumen en una tabla | Tabla de apoyo A (abajo) |
| 22 | Matriz de decisión | REST/CRUD estándar: **hilos virtuales** · Fan-out masivo donde la CPU es la factura (alta densidad por nodo): **WebFlux** (3,4× menos CPU en I/O) · Streaming con clientes lentos o control de flujo: **WebFlux** · Equipo sin experiencia reactiva, JDBC/JPA: **hilos virtuales** · Base de datos o downstream limitado: **ninguno lo arregla; dimensiona el pool o usa bulkhead** |
| 23 | 3 cosas para llevarse | (1) Los hilos virtuales eliminan el límite de hilos, no los demás límites. (2) WebFlux sigue siendo más eficiente en CPU, y eso es dinero en la nube. (3) Mide con modelo abierto y desconfía de tu propio benchmark: probes, downstream, CPU por escalón |
| 24 | Gracias + repo | QR del repositorio, comando para reproducir y contacto |

---

## Apoyo A — Tabla resumen (slide 21)

| Escenario | Hilos de plataforma | Hilos virtuales | WebFlux | Lectura |
|:--|:--|:--|:--|:--|
| I/O-bound (máx. sostenible) | **150 rps** | **≥ 1000** (n=3), ≥ 1200 (n=1) | **≥ 1000** (n=3), ≥ 1200 (n=1) | Plataforma limitada por hilos |
| I/O-bound, CPU a 1000 rps | — | 0,86 cores | **0,25 cores** | WebFlux 3,4× más eficiente |
| CPU-bound (máx. sostenible) | 2000 rps | **2500** | **2500** | Los 3 limitados por 2 vCPU |
| DB-pool (máx. sostenible) | 400 rps | 400 | 400 | El pool manda (meseta ≈ 520) |
| SSE (streams nuevos/s) | **10** | **≥ 200** | **≥ 200** | Empate VT/WebFlux con clientes rápidos |

## Apoyo B — Gráficos a usar

Todos están en `results/runs/20261125-014530/charts/`, generados por `scripts/analyze_results.py`. Son 4 paneles por escenario y hay que recortarlos para cada slide:

| Slide | Archivo | Panel |
|:--|:--|:--|
| 9 | `io-bound.png` | 1 — Achieved vs offered |
| 10 | `io-bound.png` | 2 — Tail latency (eje logarítmico) |
| 11 | `io-bound.png` | 4 — SUT CPU ⭐ |
| 12 | `io-bound.png` | 3 — Errors (curva naranja del bulkhead) |
| 13 | `cpu-bound.png` | 1 y 2 |
| 15 | `db-pool.png` | 1 — Achieved vs offered (meseta común) |
| 16 | `db-pool.png` | 3 — Errors |
| 17–18 | `streaming-sse.png` | 1 y 2 |

> Pendiente: para las slides conviene regenerar los gráficos en formato 16:9, un panel por imagen y fuente grande. Hoy son 4 paneles en una sola imagen de 24×5,5", y se leen mal proyectados.

## Apoyo C — Avisos de honestidad (decirlos en voz alta)

1. **El escalón de 1200 rps en io-bound tiene n = 1.** WireMock estaba en su límite (≈ 3600 rps hacia downstream) y el runner descartó las otras repeticiones para no medir a WireMock en lugar de Spring. La conclusión se basa en el escalón de 1000 rps, con n = 3.
2. **"≥ 1000 / ≥ 200" significa que no encontramos el límite**, no que no exista.
3. **Hardware:** 2 vCPU en `c4-standard-4` (Xeon 6, con SHA por hardware). El coste de CPU por petición depende del procesador.
4. **La *backpressure* con clientes lentos no se midió** (slide 19).
5. **El bulkhead usa un `acquire-timeout` de 1 s**, lo que infla la latencia de las peticiones OK. Con descarte rápido (≈ 50 ms) se vería distinto, y tampoco se midió.
6. La explicación del *throttling* de hilos de plataforma en CPU-bound es una correlación, no una causa demostrada.

## Apoyo D — Preguntas probables

| Pregunta | Respuesta corta |
|:--|:--|
| "¿Y con más hilos en Tomcat?" | Sube el techo de I/O (≈ hilos / 0,3 s), pero cada hilo de plataforma cuesta memoria (≈ 1 MB de pila) y más cambios de contexto. Los hilos virtuales eliminan ese ajuste |
| "¿Por qué los hilos virtuales gastan más CPU?" | Montar/desmontar el hilo, *continuations* en heap, y el cliente HTTP bloqueante del JDK frente al event loop de Netty. No lo perfilamos; es hipótesis. Sería el siguiente experimento (JFR) |
| "¿Y StructuredTaskScope?" | Sigue en preview en JDK 25: queda fuera del benchmark a propósito |
| "¿Kotlin coroutines?" | Fuera de alcance; mismo patrón de medición, repo reutilizable |
| "¿Es reproducible?" | Sí: Terraform + `run-incluster-benchmarks.ps1`, imágenes fijadas por digest y semilla registrada |

## Versión corta (25 min, 14 slides)

Slides **1, 3, 5, 7, 9, 10, 11, 13, 15, 18, 19, 22, 23, 24**, sin demo en vivo; en su lugar, una captura con el resultado del pinning dentro del slide 4.

## Checklist de preparación

- [ ] Regenerar los gráficos un panel por imagen, en 16:9 y con fuente ≥ 18 pt
- [ ] Capturas de código: `/api/aggregate` en las 3 variantes (slide 3) y el `Semaphore` del bulkhead (slide 12)
- [ ] Grabar la demo del pinning (plan B)
- [ ] QR del repositorio (slide 24)
- [ ] Ensayar con cronómetro: el bloque 3 tiende a alargarse
- [ ] Destruir la infraestructura de GCP cuando estén las capturas

