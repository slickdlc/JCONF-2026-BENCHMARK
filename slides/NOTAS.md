# Notas del presentador — JCONF 2026 Java Perú

**Fecha:** Sábado 28 de noviembre de 2026  
**Duración:** 40 min (≈30 contenido · 5 demo · 5 Q&A) — los slides marcados con forman la versión corta de 25 min (15 slides).  
**Mensaje central (una frase):**  
> Para servicios REST/CRUD, los hilos virtuales dan la escalabilidad de WebFlux con código imperativo. WebFlux sigue ganando en eficiencia de CPU, y ningún modelo de concurrencia mueve un cuello de botella que está fuera de la JVM.

---

## Bloque 1 — Gancho y contexto (≈ 4 min)

### Slide 1 — Título
- Presenta el título, tu nombre y el enfoque: no es una charla de opiniones ni de *hello worlds*, todo sale de un benchmark reproducible en GKE con Java 25 LTS y Spring Boot 4.2.

### Slide 2 — La pregunta
- Lanza la pregunta al público y haz las dos encuestas a mano alzada:
  1. ¿Quién usa WebFlux en producción hoy?
  2. ¿Quién lo eligió principalmente por rendimiento / escalabilidad?
- La mayoría adoptó Reactor en 2019–2023 porque Tomcat con hilos de plataforma se ahogaba en I/O. Hoy vamos a ver con datos reales si esa razón sigue vigente.

### Slide 3 — Los 3 contendientes
- Presenta las 3 arquitecturas que compiten (mismo código de negocio, distinta concurrencia):
  - **MVC Platform:** Tomcat 11 con 50 hilos del SO (`RestClient` + JDBC/JPA bloqueante).
  - **MVC Virtual Threads:** `spring.threads.virtual.enabled=true`, mismo código imperativo, **sin** `--enable-preview`.
  - **WebFlux:** Netty (event loop) + `WebClient` + R2DBC no bloqueante.
- **¿Por qué 50 hilos?** Es un límite realista para un contenedor de 2 vCPUs (más hilos cuestan RAM y se estorban en CPU) y nos deja ver dónde se forma la cola sin cambiar la física del problema.
- **¿Qué significa sin `--enable-preview`?** Que no usamos nada experimental: solo APIs estables (GA) listas para producción hoy en Java 25. Por eso dejamos fuera `StructuredTaskScope` (que sigue en *preview*) y usamos `CompletableFuture` + `newVirtualThreadPerTaskExecutor()`.
- **Detalle de equidad importante:** En WebFlux configuramos el pool de Reactor Netty a 1000 conexiones porque su valor por defecto es `max(CPU, 8) × 2 = 16` en un pod de 2 vCPU, lo que provocaba errores 500 artificiales.

### Slide 4 — Lo que cambió en Java 25 LTS
- ¿Por qué descartamos JDK 21 para este benchmark? Porque en JDK 21 `synchronized` fijaba (*pinning*) el hilo virtual al carrier thread (problema clásico con drivers JDBC antiguos).
- En JDK 24 (**JEP 491**) `synchronized` ya desmonta el hilo virtual sin reescribir código a `ReentrantLock`.
- En JDK 25 LTS (**JEP 506**) `ScopedValue` es final (reemplazo seguro e inmutable de `ThreadLocal`).
- Todo lo medido aquí corre en **GA, sin `--enable-preview`**.
- *(Si usas la versión corta de 25 min, menciona aquí el dato de la demo: 64 hilos virtuales en `synchronized` durmiendo 200 ms tardan ~218 ms en lugar de 6.400 ms).*

---

## Bloque 2 — Metodología (≈ 4 min)

### Slide 5 — El laboratorio
- Clúster GKE con 2 nodos `c4-standard-4` (Intel Xeon 6):
  - **Nodo SUT:** corre la app **sola**, con QoS **Guaranteed (2 vCPU, 1 GB heap G1)** y el mismo `JAVA_OPTS` en las 3 variantes.
  - **Nodo Infra:** k6 2.4.0, WireMock 3.13.2 y PostgreSQL 18.7, para que el generador de carga nunca compita por CPU con la app.
- WireMock se validó limpio hasta **3.600 rps** antes de empezar. Imágenes inmutables por digest `@sha256`.

### Slide 6 — Cómo se mide
- **Modelo abierto (`constant-arrival-rate`):** la carga ofrecida no baja aunque la app se frene. Así evitamos *coordinated omission* (el sesgo de los tests con VUs fijos que esperan al servidor).
- 3 repeticiones en orden aleatorio por escalón, pod nuevo antes de cada escenario + warmup de 45 s.
- Los percentiles (p50, p95, p99) se calculan **solo sobre respuestas OK** (en v1, respuestas 503 rápidas hacían parecer "más rápido" al perfil que fallaba 94 %).
- Reportamos media ± IC 95 % y CPU del SUT medida en la fase estable de cada escalón.

### Slide 7 — Repositorio (QR)
- Comparte el enlace y el QR del repositorio (`github.com/slickdlc/JCONF-2026-BENCHMARK`) para que quien quiera pueda seguir el código, los scripts de k6, Terraform y los resultados completos (`report.md`).
- Menciona que se puede levantar en local con `docker compose --profile mvc-virtual up -d`.

### Slide 8 — Escenarios probados
- Presenta los 4 escenarios reales que vamos a comparar a continuación:
  1. **I/O-bound (`/api/aggregate`):** fan-out paralelo a 3 servicios (100/200/300 ms).
  2. **CPU-bound (`/api/compute`):** 10.000 × SHA-256 por petición.
  3. **DB-pool (`/api/db-read`):** pool de 10 conexiones con `pg_sleep(20 ms)`.
  4. **Streaming SSE (`/api/stream`):** streams de 5 s (200 eventos × 25 ms).
---

## Bloque 3 — Resultados (≈ 16 min)

### 3.1 I/O-bound (fan-out 100 / 200 / 300 ms)

#### Slide 9 — `/api/aggregate` e hipótesis
- Cada petición llama en paralelo a 3 servicios (100, 200 y 300 ms). Latencia ideal = 300 ms.
- Muestra la diferencia de código: `CompletableFuture` (con pool de 50/150 en Platform o `Executors.newVirtualThreadPerTaskExecutor()` en Virtual Threads) frente a `Mono.zip` en WebFlux.
- Con 50 hilos de plataforma en Tomcat, la Ley de Little nos da el techo teórico: `50 / 0,3 s ≈ 166 rps`.

#### Slide 10 — Throughput
- **Platform:** máximo sostenible **150 rps** (meseta en ~199 rps).
- **Virtual Threads y WebFlux:** siguen la diagonal 1:1 hasta **1.000 rps** sin saturarse (y 1.200 rps con n = 1).
- **Aviso de honestidad:** El escalón de 1.200 rps tiene `n = 1` porque WireMock llegaba a su límite (~3.600 rps downstream = 3 × 1.200) y el runner descartó las otras repeticiones para no medir a WireMock. La conclusión sólida se basa en **1.000 rps (n = 3)**. "`≥ 1.000`" significa que no encontramos su límite, no que no exista.

#### Slide 11 — Latencia: la cola invisible
- A 300 rps, Platform reporta **0 % de errores HTTP**, pero su **p99 es 9.023 ms** (9 segundos en cola). Virtual Threads y WebFlux responden en **302 ms**.
- Lección de observabilidad: si solo alertas por códigos 5xx, no ves que tus usuarios están esperando 9 segundos.

#### Slide 12 — ⭐ La diferencia real: CPU
- Aquí está la matiz más importante de toda la charla: en latencia y throughput empatan, pero **la factura de CPU no es igual**.
- A 1.000 rps: Virtual Threads consume **0,86 cores** frente a **0,25 cores** de WebFlux (**3,4× más CPU**). A 600 rps: 0,44 vs 0,17 (**2,6×**).
- **Por qué (hipótesis):** montar/desmontar continuations en heap y el cliente HTTP bloqueante del JDK frente al event loop de Netty. No lo perfilamos aún (siguiente experimento: JFR).

#### Slide 13 — Hilos virtuales sin freno + Bulkhead
- Un `Semaphore(50)` delante de `/api/aggregate` limita a **170 rps** y descarta el exceso con `503` (13,6 % errores a 200 rps, 71 % a 600 rps), protegiendo al downstream.
- **Aviso de honestidad:** En nuestro test usamos `acquire-timeout = 1 s`, por eso la latencia p99 de las peticiones OK subió a **1.300 ms** (1 s esperando el semáforo + 0,3 s de trabajo). Con descarte rápido (~50 ms) protegerías el downstream sin inflar la latencia OK.

### 3.2 CPU-bound (10.000 × SHA-256)

#### Slide 14 — Ningún modelo crea CPU
- Hasta 2.000 rps los 3 escalan idéntico con el mismo costo por petición (~0,7 ms en Xeon 6 con SHA por hardware).
- Al límite de 2 vCPU: Virtual Threads y WebFlux sostienen **2.500 rps**; Platform satura en **2.000 rps** (a 2.500 rps, p99: Platform 698 ms · VT 61 ms · WebFlux 28 ms).

#### Slide 15 — ¿Por qué pierde Platform cerca del límite?
- Con 50 hilos compitiendo por 2 vCPU hay más cambios de contexto y aparece **CFS throttling**: **~171 s** acumulados por ejecución frente a **3,1 s** (VT) y **9,3 s** (WebFlux).
- **Aviso de honestidad:** Es una correlación observada en `cgroup cpu.stat`; preséntalo como hipótesis con evidencia, no como causa única demostrada.

### 3.3 DB-pool (10 conexiones · 20 ms por consulta)

#### Slide 16 — El embudo
- Techo teórico del pool: `10 / 0,02 s = 500 rps`.
- **Los 3 se estancan exactamente igual:** 400 rps sostenibles, meseta en ~520 rps y por encima **p99 ≈ 3,1 s** en los tres. Ni R2DBC ni Loom multiplican las conexiones de Postgres.

#### Slide 17 — Más hilos ≠ más base de datos
- Virtual Threads es el **único con errores** al saturarse el pool (**0,8–1,0 %** a 600–800 rps vs 0 % en Platform y WebFlux).
- Miles de hilos virtuales llegan sin freno hasta `HikariPool.getConnection()` y agotan el timeout de 5 s.
- Lección: dimensiona el pool o pon un **bulkhead** delante.

### 3.4 Streaming SSE (streams de 5 s = 200 eventos × 25 ms)

#### Slide 18 — Un hilo por stream
- Platform (50 hilos productores) aguanta **10 streams nuevos/s** (`50 / 5 s`).
- A 20/s el primer byte (TTFB p95) tarda **27,6 s**. A 80/s solo el **19,2 %** de los streams se completa.

#### Slide 19 — Empate técnico: VT = WebFlux
- Con clientes rápidos, ambos llegan a **200 streams nuevos/s** (~1.000 streams abiertos a la vez), **100 % completos**, p99 ≈ 5,05 s y CPU similar (0,67 vs 0,59 cores).

#### Slide 20 — Lo que NO medimos
- **Aviso de honestidad:** k6 lee los streams a toda velocidad, así que **no medimos *backpressure* con clientes lentos**.
- Si tus clientes leen lento (redes móviles), WebFlux tiene operadores explícitos (`request(n)`, `onBackpressureBuffer`, `drop`, `sample`), mientras que MVC con hilos virtuales hace bloqueo implícito en el socket TCP.

---

## Bloque 4 — Demo en vivo (≈ 5 min)

### Slide 21 — Demo: Pinning en JDK 25 y ScopedValue
- Ejecuta contra la app de Virtual Threads (`:8082`):
  1. `curl "localhost:8082/api/demo/pinning?mode=synchronized&threads=64&sleepMs=200"` → muestra `wallMs ≈ 218` frente a `wallMsIfPinned = 6400` (en 2 carriers).
  2. `curl localhost:8082/api/demo/threadlocal?kbSize=1024` vs `curl localhost:8082/api/demo/scopedvalue` → explica el costo de memoria de `ThreadLocal` a escala Loom (100k hilos × 1 MB = 100 GB) frente a `ScopedValue` (final en JDK 25).
- **Plan B:** si falla la red, levanta en local con `docker compose --profile mvc-virtual up -d` o muestra una captura pregrabada.

---

## Bloque 5 — Decisión y cierre (≈ 4 min)

### Slide 22 — Resumen en una tabla
- Deja que la audiencia vea los 5 escenarios juntos: Platform limitado en I/O y SSE; WebFlux y VT empatados en throughput/latencia, con WebFlux ganando 3,4× en CPU en I/O; DB-pool igual para todos.

### Slide 23 — Matriz de decisión
- **REST/CRUD estándar o equipo con JDBC/JPA:** Virtual Threads.
- **Fan-out masivo donde la CPU es la factura (alta densidad por nodo):** WebFlux (3,4× menos CPU).
- **Streaming con clientes lentos / backpressure:** WebFlux.
- **BD o downstream limitado:** ninguno lo arregla; dimensiona el pool o usa bulkhead.

### Slide 24 — 3 cosas para llevarse
1. Los hilos virtuales eliminan el límite de hilos, **no los demás límites** (CPU, pool BD, downstream).
2. WebFlux sigue siendo **más eficiente en CPU**, y eso es dinero en la nube.
3. Mide con **modelo abierto** y **desconfía de tu propio benchmark** (probes K8s, downstream, CPU por escalón).

### Slide 25 — Gracias + Repo
- Muestra el QR del repo, el comando `docker compose --profile mvc-virtual up -d` y abre turno de preguntas.

---

## Apoyo — Respuestas rápidas para preguntas probables

| Pregunta | Respuesta corta |
|:--|:--|
| **¿Y con más hilos en Tomcat?** | Sube el techo de I/O (`≈ hilos / 0,3 s`), pero cada hilo cuesta ~1 MB de pila y más cambios de contexto. Virtual Threads elimina ese ajuste manual. |
| **¿Por qué Virtual Threads gasta más CPU?** | Montar/desmontar el hilo, *continuations* en heap y el cliente HTTP bloqueante del JDK frente al event loop de Netty. Es hipótesis; el siguiente paso es perfilar con JFR. |
| **¿Y `StructuredTaskScope`?** | Sigue en preview en JDK 25; quedó fuera del benchmark a propósito para medir solo APIs GA de producción. |
| **¿Kotlin coroutines?** | Fuera de alcance; aplica el mismo patrón de medición y el repositorio es reutilizable. |
| **¿Es reproducible?** | Sí: Terraform + `run-incluster-benchmarks.ps1`, imágenes fijadas por digest `@sha256` y semilla registrada (`17451`). |
