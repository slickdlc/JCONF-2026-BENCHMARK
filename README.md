# 🔬 Benchmark: Virtual Threads vs WebFlux vs Platform Threads en Spring Boot

> Repositorio de código y suite de benchmarks para la conferencia:  
> **"¿Todavía necesitas programación reactiva? Virtual Threads vs WebFlux en Spring Boot, con datos reales"**

---

## 📋 Resumen del Proyecto

Este laboratorio compara de manera empírica, reproducible y bajo aislamiento de recursos las 3 arquitecturas de concurrencia líderes en el ecosistema Java / Spring Boot:

1. **`app-mvc-platform`**: Spring MVC tradicional con pool de Platform Threads (Tomcat configurado a 50 hilos del sistema operativo).
2. **`app-mvc-virtual`**: Spring MVC con **Virtual Threads** (`spring.threads.virtual.enabled=true`); el fan-out usa `Executors.newVirtualThreadPerTaskExecutor()` (API estable, sin `--enable-preview`).
3. **`app-webflux`**: Spring WebFlux totalmente no bloqueante con Netty, Project Reactor (`Mono`/`Flux`) y R2DBC.

### 🧱 Stack (estado del arte, noviembre 2026)

Solo se usan versiones con soporte vigente y **ninguna característica en preview**: el benchmark mide lo que un equipo pondría hoy en producción.

| Componente | Versión | Nota |
|:--|:--|:--|
| JDK | **25 LTS** (Temurin 25.0.5.1, `eclipse-temurin:25.0.5.1_2-jre-noble`) | JEP 491: `synchronized` ya no fija (*pin*) el hilo virtual. JDK 21 queda descartado |
| Spring Boot | **4.2.0** (Spring Framework 7.1, Hibernate 7.4, Jackson 3.1, Tomcat 11, Reactor 2026.0, Micrometer 1.18) | Boot 3.x ya no tiene soporte OSS |
| Pools / drivers | HikariCP 7.1, PostgreSQL JDBC 42.7.14, r2dbc-postgresql 1.1.3 | gestionados por el BOM de Boot |
| Build | Maven 3.9.16 (wrapper, con checksum SHA-256) | |
| PostgreSQL | **18.7** | volumen en `/var/lib/postgresql` (cambio de PG 18) |
| WireMock | 3.13.2 (estable; 4.x sigue en beta) | |
| k6 | **2.4.0** | |
| Prometheus / Grafana | 3.16.0 / 13.3.1 | |
| GKE | canal REGULAR, nodos **`c4-standard-4`** (Intel Xeon 6) con Hyperdisk Balanced + gVNIC | C2 es de generación anterior |
| Terraform | ≥ 1.12, provider `google` **8.x** | |
| Métricas de Loom | `micrometer-java21` en las 3 variantes: `jvm.threads.virtual.pinned`, `.live{mounted,queued}`, `.parallelism` | sustituye a `-Djdk.tracePinnedThreads` (eliminado en JDK 24) |

---

## 🏗️ Arquitectura de la Suite

```
                     ┌──────────────────────────────────────────────┐
                     │          k6 2.x Load Testing Engine          │
                     │  (constant-arrival-rate, escalones de carga) │
                     └──────────────────────┬───────────────────────┘
                                            │ HTTP / SSE
                    ┌───────────────────────┴───────────────────────┐
                    │                                               │
             (Port 8081)                       (Port 8082)     (Port 8083)
         ┌───────────────────┐             ┌─────────────────┐ ┌──────────────┐
         │ app-mvc-platform  │             │ app-mvc-virtual │ │ app-webflux  │
         │ (Platform Threads)│             │ (Virtual Threads│ │  (Reactor /  │
         │   Tomcat max=50   │             │  JDK 25 Loom)   │ │    Netty)    │
         └─────────┬─────────┘             └────────┬────────┘ └──────┬───────┘
                   │                                │                 │
                   └─────────────────┬──────────────┴─────────────────┘
                                     │
           ┌─────────────────────────┴────────────────────────┐
           │                                                  │
           ▼ (HTTP calls con delay)                           ▼ (SQL / R2DBC queries)
┌───────────────────────┐                          ┌───────────────────────┐
│       WireMock        │                          │      PostgreSQL       │
│  - Service A: 100ms   │                          │  - 1,000 seeded items │
│  - Service B: 200ms   │                          │  - Pool max-size: 10  │
│  - Service C: 300ms   │                          └───────────────────────┘
└───────────────────────┘
                                     │
                                     ▼ (Scrape Actuator / Prometheus)
                          ┌───────────────────────┐
                          │ Prometheus & Grafana  │
                          │   (localhost:3000)    │
                          └───────────────────────┘
```

---

## ⚠️ Estado de los resultados (v1 → v2)

Los resultados v1 (`results/*.csv`, 22-nov) **no deben usarse para conclusiones** sobre I/O-bound ni SSE:

| Hallazgo en v1 | Causa | Corrección v2 |
|:--|:--|:--|
| I/O: las 3 variantes ≈ 32 rps | WireMock con hilos bloqueados por `fixedDelay` (≈25 hilos Jetty / 0,6 s) | WireMock `--async-response-enabled`, sin journal; **validación previa de capacidad** (`scenario-downstream-validation.js`) |
| I/O: VT 94% errores pero “mejor latencia” | Gráficos calculaban percentiles con errores rápidos; VT sin límite → tormenta contra un downstream saturado | Percentiles **solo de respuestas OK**; perfil `mvc-virtual-bulkhead` (Semaphore) |
| WebFlux I/O con errores 500 | Pool por defecto de Reactor Netty (16 conexiones) | Pool explícito (1000) y mismos timeouts que MVC |
| SSE: VT ≈ WebFlux ≈ 5 s, techo por k6 | Modelo cerrado de k6 (VUs/5,5 s) e imagen distinta al código | Modelo abierto, conteo de eventos, duración del stream como métrica primaria |
| DB-pool: 3 variantes iguales | CPU de Postgres (`ORDER BY RANDOM()`) | Lectura indexada + `pg_sleep(20ms)` → el **pool** es el cuello (≈500 rps teóricos) |
| Heap “1536 MB” | `JAVA_OPTS` del Dockerfile (`-Xmx256m`) prevalece sobre `JAVA_TOOL_OPTIONS` | Un único `JAVA_OPTS` idéntico (G1, 1 GB, 2 CPU) + flags efectivos registrados |
| JDK 21 + API en preview (`--enable-preview`), Spring Boot 3.4.1, PG 17, k6 0.56, Prometheus 2, nodos C2 | Stack desactualizado: con JDK 21 los hilos virtuales sí sufren *pinning* en `synchronized` | **JDK 25 LTS**, Boot 4.2, sin preview, PG 18, k6 2.4, Prometheus 3, nodos C4 (ver tabla "Stack") |
| JFR solo en VT, recursos Burstable, apps compartiendo nodo con k6 | — | Sin JFR, QoS Guaranteed (2 CPU), nodo SUT dedicado (`bench-role=sut`) |
| 1 ejecución, fases mezcladas | Modelo `ramping-vus` | Escalones `constant-arrival-rate`, N repeticiones aleatorizadas, IC 95% |

---

## 🧪 Metodología v3 (GKE)

1. `.\scripts\push-images-gke.ps1 -ProjectId <id>` → imágenes etiquetadas con el **SHA de git**.
2. `.\scripts\deploy-gke.ps1 -ProjectId <id> -Tag <sha>` → etiqueta nodos (`bench-role=sut|infra`) y despliega.
3. `.\scripts\run-incluster-benchmarks.ps1 -Runs 3` → valida WireMock, ejecuta 4 perfiles × 4 escenarios × 3 repeticiones en orden aleatorio, reiniciando el pod antes de cada escenario.
4. `python scripts/analyze_results.py results/runs/<RUNSET>` → `report.md`, `summary.csv`, `charts/*.png`.

Cada escenario sube carga en **escalones de tasa fija** (modelo abierto) y reporta por escalón: `ok_rps`, p50/p95/p99 de respuestas OK, % errores, iteraciones descartadas, **CPU del SUT en ese escalón** y el **máximo throughput sostenible** (escalón más alto en el que la *mayoría* de las repeticiones cumple el SLO; se toleran ≤ 0,1 % de iteraciones descartadas). También se capturan métricas Prometheus del servidor, digest de imagen, flags efectivos de la JVM y **reinicios del pod con su instante**: los escalones que no terminaron antes del primer reinicio se **excluyen** del informe (los anteriores siguen siendo válidos).

Los escalones están en un único sitio, [`load-tests/gcp/steps.json`](load-tests/gcp/steps.json):

| Escenario | Escalones (req/s ofrecidos) | Capacidad teórica esperada |
|:--|:--|:--|
| io-bound | 50 → 1.200 (Platform y bulkhead hasta 600) | Platform ≈ 166 rps (50 hilos / 0,3 s); VT/WebFlux limitados por CPU. WireMock se valida hasta 3× el escalón más alto |
| cpu-bound | 100 → 3.000 | Igual para todos (2 vCPU). En C4 cada petición cuesta ≈ 0,8 ms de CPU → saturación ≈ 2.500 rps |
| db-pool | 100 → 800 | ≈ 500 rps para todos (10 conexiones / 20 ms) |
| streaming-sse | 5 → 200 streams nuevos/s (Platform hasta 80) | Platform ≈ 10/s (50 hilos productores × 5 s); VT/WebFlux mayor |

**Probes y Actuator:** Actuator escucha en un puerto propio (`8090`, `MANAGEMENT_SERVER_PORT`), y las probes usan `/actuator/health/liveness` y `/readiness`, que **no** incluyen el health check de la BD. Con la configuración v2 (`/actuator/health` en el puerto de la app), la *liveness* esperaba una conexión del pool saturado (db-pool) o un hilo libre de Tomcat (io-bound con hilos de plataforma) y Kubernetes **reiniciaba el pod en mitad del escenario**.

### Ejecución incremental (reutilizar una ejecución anterior)

Atajo en un solo comando (comprueba el contexto, despliega con las imágenes de la base, muestra el plan, pide confirmación, ejecuta y verifica):

```powershell
.\run-gaps.ps1 -ProjectId <id>                                                  # fase 1: solo huecos
.\run-gaps.ps1 -ProjectId <id> -Phase extend -Baseline results/runs/<RUNSET_FASE_1> -SkipDeploy   # fase 2
```

Cada fase usa la anterior como base, y el informe fusiona toda la cadena (`A <- B <- C`).

Paso a paso:

```powershell
# 1. Desplegar las MISMAS imágenes que midió la ejecución base, por digest @sha256
#    (las etiquetas git pueden no existir en el registro; los digests son inmutables):
.\scripts\deploy-gke.ps1 -ProjectId <id> -ImagesFromRunSet results/runs/20261124-090229
# 2. Ver qué se ejecutaría y por qué (no toca el clúster):
.\scripts\run-incluster-benchmarks.ps1 -Baseline results/runs/20261124-090229 -DryRun
# 3. Ejecutar solo lo que falta. El informe final fusiona ambas ejecuciones:
.\scripts\run-incluster-benchmarks.ps1 -Baseline results/runs/20261124-090229
```
```bash
TAG=ce2a108 ./scripts/deploy-gke.sh <id>
BASELINE=results/runs/20261124-090229 DRY_RUN=1 ./scripts/run-incluster-benchmarks.sh
BASELINE=results/runs/20261124-090229 ./scripts/run-incluster-benchmarks.sh
```

El planificador (`analyze_results.py --make-plan`) compara `steps.json` con los escalones **válidos** de la ejecución base y programa, por escenario, perfil y repetición, solo lo que falta:
- escalones invalidados por un reinicio del pod o por una ejecución fallida;
- escalones nuevos por encima del máximo medido, **solo** para perfiles sin punto de saturación (por ejemplo, Platform en io-bound no se vuelve a llevar a 1.200 rps porque ya se saturó en 200).

Cada ejecución nueva arranca un JVM limpio y lo calienta 45 s a la carga sostenible más alta de la base por debajo del primer escalón a medir. Si la imagen desplegada no coincide con la de la base, el runner se detiene (`-AllowImageChange` lo permite). En el informe, la columna `src` indica de qué ejecución sale cada escalón; si un mismo escalón y repetición existen en ambas, gana el resultado nuevo válido.

> Limitación conocida: k6 lee el stream SSE tan rápido como puede, así que el escenario mide **capacidad de streams concurrentes**, no *backpressure* con clientes lentos. Para eso hace falta un cliente que lea despacio.

---

## 🎯 Escenarios de Prueba (k6)

La suite cuenta con dos niveles de intensidad según el objetivo:
* **`load-tests/local/` (Smoke test rápido ~50s, 30–80 VUs):** Diseñado para verificar el pipeline en tu laptop sin sobrecalentar el hardware.
* **`load-tests/gcp/` (Benchmark formal de producción 3 a 3.5 min, 150–200 VUs):** Diseñado para GKE. Incluye 30s de calentamiento para el compilador JIT C2, 60s de estado estacionario (*steady-state*), 90s de saturación extrema y 30s de cooldown/recolección ZGC.

| Escenario | Endpoint | Local (Duración / VUs) | GCP Cloud (Duración / VUs) | Qué se Evalúa |
|:---|:---|:---:|:---:|:---|
| **1. I/O-Bound** | `/api/aggregate` | 50s / 80 VUs | **Escalones 50→1.200 req/s (modelo abierto)** | 3 llamadas downstream concurrentes (hasta 3.600 req/s hacia WireMock, validado antes). Mide en qué carga Platform Threads se satura (≈166 rps teóricos) frente a Loom y WebFlux, y el efecto del bulkhead en VT. |
| **2. CPU-Bound** | `/api/compute` | 45s / 30 VUs | **Escalones 100→3.000 req/s** | 10.000 iteraciones SHA-256 por petición. Con 2 vCPU todos los modelos deben estancarse en el mismo techo; las diferencias reflejan el coste por petición de cada stack. |
| **3. DB Connection Pool** | `/api/db-read` | 45s / 40 VUs | **Escalones 100→800 req/s** | Lectura indexada + `pg_sleep(20 ms)` con pool = 10 (HikariCP / R2DBC): capacidad teórica ≈ 500 rps en los tres modelos. Por encima, las peticiones se encolan en el pool (efecto embudo). |
| **4. Streaming & SSE** | `/api/stream` | 45s / 40 VUs | **Escalones 5→200 streams nuevos/s** | Streams de 5 s (200 eventos × 25 ms): mide la **capacidad de streams concurrentes** (Platform limitado a 50 productores). No mide *backpressure* con clientes lentos (k6 lee rápido). |

---

## 🚀 Inicio Rápido (3 Comandos)

### 1. Iniciar Infraestructura Compartida
Levanta WireMock, PostgreSQL (con 1,000 registros poblados), Prometheus y Grafana:

```bash
docker compose up -d wiremock postgres prometheus grafana
```

### 2. Probar una Variante Individual
Levanta una variante a la vez (evita contención de CPU) usando perfiles:

```bash
# Opción A: Virtual Threads (Puerto 8082)
docker compose --profile mvc-virtual up -d

# Opción B: WebFlux (Puerto 8083)
docker compose --profile webflux up -d

# Opción C: Platform Threads (Puerto 8081)
docker compose --profile mvc-platform up -d
```

### 3. Ejecutar los Tests de Carga
```bash
# Probar I/O-bound contra Virtual Threads:
k6 run --env TARGET_URL=http://localhost:8082 load-tests/scenario-io-bound.js

# O correr un escenario individual con el runner automático:
# PowerShell:
.\scripts\run-single.ps1 mvc-virtual io-bound
# Bash:
./scripts/run-single.sh mvc-virtual io-bound

# O correr la suite completa automatizada:
# En Linux/macOS:
./scripts/run-all-benchmarks.sh

# En Windows PowerShell:
.\scripts\run-all-benchmarks.ps1
```

---

## ☸️ Ejecución en Kubernetes (K8s)

El proyecto cuenta con dos conjuntos separados de manifiestos Kubernetes según el entorno de destino:

### 📁 Estructura de Manifiestos (`./k8s`)

1. **`k8s/local/` (Para Minikube, Kind o Docker Desktop K8s):**
   * Configurado con recursos reducidos (`250m - 500m` CPU, `256Mi - 512Mi` RAM) para permitir que los 7 microservicios corran cómodamente en una laptop sin saturar la máquina anfitriona.
2. **`k8s/gcp/` (Para Google Kubernetes Engine en la Nube):**
   * Configurado para instancias `c4-standard-4`, con nodo dedicado para la app bajo prueba:
     * **Apps (`app-*`, nodo `bench-role=sut`):** QoS Guaranteed `2000m` / `2048Mi`, JVM idéntica en las 3: `-XX:+UseG1GC -Xms1g -Xmx1g -XX:ActiveProcessorCount=2` (vía `JAVA_OPTS`).
     * **WireMock (nodo infra):** `1000m` request / `2000m` limit, `1536Mi`, respuestas asíncronas, sin request journal.
     * **PostgreSQL (nodo infra):** `500m` / `1000m`, `1024Mi`, `max_connections=200`.
     * **k6-runner (nodo infra):** `1000m` / `2000m`.
     * **Prometheus & Grafana (nodo infra):** `100m` / `500m` CPU, `256Mi` / `512Mi` RAM.

### Manifiestos incluidos en cada directorio:
- `00-namespace.yaml`: Namespace dedicado `benchmark`.
- `01-postgres.yaml`: PostgreSQL 18.7 con `init.sql` precargado (1,000 registros).
- `02-wiremock.yaml`: WireMock 3.13.2 con los mocks downstream preconfigurados.
- `03-monitoring.yaml`: Prometheus + Grafana con dashboards de métricas preconfigurados.
- `app-mvc-platform.yaml`, `app-mvc-virtual.yaml`, `app-webflux.yaml`: Despliegues de las aplicaciones bajo prueba.

### 1. Desplegar Infraestructura Base en K8s
```bash
# En Windows PowerShell:
.\scripts\deploy-k8s-infra.ps1

# En Linux/macOS:
./scripts/deploy-k8s-infra.sh
```

### 2. Ejecutar un Escenario Individual en K8s
Agrega la bandera `-K8s` (o `k8s`):
```powershell
# En Windows PowerShell:
.\scripts\run-single.ps1 mvc-platform io-bound -K8s
.\scripts\run-single.ps1 mvc-virtual io-bound -K8s
.\scripts\run-single.ps1 webflux io-bound -K8s
```
```bash
# En Linux/macOS:
./scripts/run-single.sh mvc-platform io-bound --k8s
./scripts/run-single.sh mvc-virtual io-bound --k8s
./scripts/run-single.sh webflux io-bound --k8s
```

### 3. Ejecutar la Suite Completa de Benchmarks en K8s
El script construye las imágenes, las carga en Minikube (si está activo), despliega cada variante de forma aislada, realiza el warm-up JIT, corre los 4 escenarios de k6 y limpia los recursos automáticamente entre cada variante:
```powershell
# En Windows PowerShell:
.\scripts\run-all-benchmarks.ps1 -K8s
```
```bash
# En Linux/macOS:
./scripts/run-all-benchmarks.sh --k8s
```

### 4. Limpieza de Recursos en K8s Local
```powershell
.\scripts\deploy-k8s-infra.ps1 -Delete
```
```bash
./scripts/deploy-k8s-infra.sh --delete
```

---

## ☁️ Infraestructura en Google Cloud (Terraform + GKE)

Para realizar pruebas de rendimiento en condiciones de producción sin el ruido de virtualización local ni límites de hardware de escritorio, el proyecto incluye infraestructura como código lista en `./terraform`:

### Arquitectura en GCP:
- **GKE Standard (Zonal `us-central1-a`):** Control total de CPU/RAM física sin el redimensionamiento dinámico opaco de Autopilot, y sin variabilidad de red inter-zona.
- **Node Pool Dedicado (`c4-standard-4`):** Generación actual (Intel Xeon 6), 4 vCPU / 15 GB, disco de arranque `hyperdisk-balanced` y gVNIC (ambos obligatorios en C4). Alternativa AMD: `c4d-standard-4`.
- **Congelación de versiones:** exclusión de mantenimiento `NO_UPGRADES` de 30 días (`campaign_freeze_start`), para que GKE no cambie kernel/containerd/kubelet a mitad de la campaña.
- **VPC Nativa + Cloud NAT:** Nodos privados con salida a internet controlada para descargar imágenes públicas de Docker Hub (PostgreSQL, WireMock, Prometheus, Grafana).
- **Google Artifact Registry:** Repositorio privado Docker (`benchmark-images`) para las imágenes de los microservicios.

---

### 💰 Estimación y Advertencia de Costos en GCP

> [!WARNING]
> **REGLA DE ORO:** La facturación en la nube se cobra por segundo/hora mientras los recursos existan. Ejecuta `terraform destroy` en cuanto termines tus pruebas para evitar cobros residuales innecesarios.

#### Desglose de Costos por Hora (Clúster Activo):
| Recurso | Especificación | Costo Estimado |
|:---|:---|:---:|
| **GKE Control Plane** | Tarifa de gestión de GKE | **$0.00 / mes\*** |
| **2 Nodos `c4-standard-4`** | 8 vCPUs (Intel Xeon 6) + 30 GB RAM total | **~$0.40–0.45 USD / hora** (verificar en la calculadora de GCP) |
| **Almacenamiento** | 2 x 50 GB `hyperdisk-balanced` (100 GB total) | **~$0.02 USD / hora** |
| **Cloud NAT + Router** | Gateway de salida a internet | **~$0.01 USD / hora** |
| **Artifact Registry** | Repositorio Docker (~600 MB) | **<$0.01 USD** |
| **TOTAL ESTIMADO POR HORA** | **Toda la infraestructura activa corriendo tests** | **~$0.45 - $0.50 USD / hora** |

*\*Google Cloud otorga un crédito mensual gratuito de **$74.40 USD** por cuenta de facturación, lo que hace que el primer clúster zonal de GKE tenga costo **$0 de gestión**. Si dispones de los **$300 USD de bienvenida** de Google Cloud, el costo real será **$0.00**.*

* **Sesión típica de pruebas (2 a 3 horas):** ~$1.00 - $1.50 USD (~S/. 5.50 PEN).
* **Opción Ultra-Económica:** Puedes cambiar en `terraform.tfvars` el tipo de máquina a `machine_type = "e2-standard-4"`, reduciendo el costo a **~$0.28 USD / hora**.

---

### 📋 Guía Paso a Paso para Replicar en GCP

#### Paso 0: Prerrequisitos y Autenticación
1. Tener instalado el CLI de Google Cloud (`gcloud`) y el plugin de autenticación para Kubernetes:
   ```powershell
   winget install Google.CloudSDK
   gcloud components install gke-gcloud-auth-plugin
   ```
2. Iniciar sesión y habilitar Application Default Credentials para Terraform:
   ```bash
   # Login de cuenta y consola:
   gcloud auth login

   # Login para que Terraform se autentique automáticamente:
   gcloud auth application-default login

   # Fijar tu proyecto de GCP:
   gcloud config set project TU_PROJECT_ID
   ```
3. Habilitar las APIs de Google Cloud necesarias:
   ```bash
   gcloud services enable compute.googleapis.com container.googleapis.com artifactregistry.googleapis.com
   ```

#### Paso 1: Provisionar la Infraestructura con Terraform
```powershell
cd terraform

# Copiar la plantilla de variables
Copy-Item terraform.tfvars.example terraform.tfvars
```
Edita `terraform.tfvars` con tu ID de proyecto real:
```hcl
project_id   = "tu-gcp-project-id"
region       = "us-central1"
zone         = "us-central1-a"
cluster_name = "benchmark-gke"
machine_type = "c4-standard-4"
disk_type    = "hyperdisk-balanced"
node_count   = 2
campaign_freeze_start = "2026-11-23T00:00:00Z"   # inicio de la congelación de 30 días
```
Aplica la configuración:
```powershell
terraform init
terraform plan
terraform apply
```
*(Tardará entre 5 y 7 minutos en crear la VPC, Cloud NAT, Artifact Registry y el clúster GKE).*

#### Paso 2: Conectar `kubectl` al Clúster de GKE
Regresa a la raíz del repositorio y autentica tu cliente Kubernetes:
```powershell
cd ..
gcloud container clusters get-credentials benchmark-gke --zone us-central1-a --project TU_PROJECT_ID
```
Verifica la conexión viendo los nodos en estado Ready:
```powershell
kubectl get nodes
```

#### Paso 3: Compilar y Subir Imágenes a Artifact Registry

**Opción A: Con Docker Desktop local**
El script compila los JARs con Maven, construye las imágenes Docker locales y las sube autenticado a Google Artifact Registry:
```powershell
# En Windows PowerShell:
.\scripts\push-images-gke.ps1 -ProjectId "TU_PROJECT_ID"

# En Linux/macOS:
./scripts/push-images-gke.sh "TU_PROJECT_ID"
```

**Opción B: Sin Docker local (Google Cloud Build en la nube)**
Si Docker Desktop no está instalado o tarda en iniciar, puedes compilar los JARs y construir las imágenes directamente en la infraestructura de GCP (aprovechando los 120 minutos gratis diarios de Cloud Build):
```powershell
# 1. Habilitar Cloud Build
gcloud services enable cloudbuild.googleapis.com

# 2. Compilar JARs con Maven
mvn clean package -DskipTests

# 3. Enviar a compilar y etiquetar directamente en Artifact Registry
gcloud builds submit app-mvc-platform --tag us-central1-docker.pkg.dev/TU_PROJECT_ID/benchmark-images/benchmark-mvc-platform:latest
gcloud builds submit app-mvc-virtual  --tag us-central1-docker.pkg.dev/TU_PROJECT_ID/benchmark-images/benchmark-mvc-virtual:latest
gcloud builds submit app-webflux      --tag us-central1-docker.pkg.dev/TU_PROJECT_ID/benchmark-images/benchmark-webflux:latest
```

#### Paso 4: Desplegar la Suite de Microservicios en GKE
Despliega PostgreSQL, WireMock, Prometheus, Grafana y los microservicios apuntando al registro remoto:
```powershell
# En Windows PowerShell:
.\scripts\deploy-gke.ps1 -ProjectId "TU_PROJECT_ID"

# En Linux/macOS:
./scripts/deploy-gke.sh "TU_PROJECT_ID"
```
Verifica que todos los pods alcancen el estado `1/1 Running`:
```powershell
kubectl get pods -n benchmark
```

> [!TIP]
> **¿Qué hacer si los pods quedan en `ImagePullBackOff`?**  
> Si aplicaste los manifiestos antes de que las imágenes terminaran de construirse en Artifact Registry, Kubernetes esperará en un ciclo de reintentos (*back-off*). Una vez subidas las imágenes, fuerza a Kubernetes a reiniciar los pods inmediatamente:
> ```powershell
> kubectl rollout restart deployment -n benchmark app-mvc-platform app-mvc-virtual app-webflux
> ```

#### Paso 5: Ejecutar los Benchmarks contra GKE (In-Cluster & Aislado)
Para eliminar todo sesgo de red WAN y saturación de sockets locales, los benchmarks en GCP se ejecutan mediante un pod dedicado de **k6 dentro del cluster (`k6-runner`)** con **aislamiento estricto de pods** (cada variante se prueba apagando temporalmente las demás a 0 réplicas):
```powershell
# En Windows PowerShell:
# Ejecuta la suite completa nativa in-cluster (12 tests, 3 a 3.5 min cada uno, ~42 min total):
.\scripts\run-all-benchmarks.ps1 -Gcp
# O invocando directamente el runner in-cluster:
.\scripts\run-incluster-benchmarks.ps1
```
```bash
# En Linux / macOS / Cloud Shell:
./scripts/run-all-benchmarks.sh --gcp
# O directamente:
./scripts/run-incluster-benchmarks.sh
```

#### Paso 6: Generar los Gráficos de Resultados
Al terminar, procesa los datos brutos en gráficos listos para diapositivas:
```powershell
python scripts/plot_results.py
```
Los gráficos se exportarán en `results/charts/*.png`.

#### Paso 7: Destrucción de Recursos (Obligatorio para evitar costos)
Una vez que hayas guardado tus métricas y gráficos:
```powershell
# 1. Eliminar las cargas de trabajo de Kubernetes:
.\scripts\deploy-gke.ps1 -ProjectId "TU_PROJECT_ID" -Delete

# 2. Destruir clúster, VPC y almacenamiento en GCP con Terraform:
cd terraform
terraform destroy
```

---

## 📊 Monitoreo y Observabilidad en Tiempo Real

El stack incluye un dashboard de Grafana preconfigurado con las métricas críticas del benchmark:

- **URL:** [http://localhost:3000](http://localhost:3000) (usuario: `admin`, clave: `admin`)
- **Paneles Incluidos:**
  1. **HTTP Request Rate (RPS):** Throughput comparado en tiempo real.
  2. **Response Time p95 (ms):** Latencia percibida por el percentil 95.
  3. **Response Time p99 (ms):** Latencia en el percentil 99 bajo alta concurrencia.
  4. **Live Threads Count:** Crecimiento de hilos del SO vs Virtual Threads.
  5. **JVM Heap Memory Usage:** Consumo de memoria viva (Heap y Non-Heap).
  6. **JVM GC Pauses (Duration & Count):** Frecuencia y pausas del Garbage Collector.
  7. **HikariCP Connection Pool:** Conexiones activas vs pendientes en espera.
  8. **Process & System CPU Usage (%):** Porcentaje de uso de núcleos.

---

## 📈 Generación de Gráficos para Slides

Después de ejecutar los benchmarks, puedes transformar los datos brutos (`CSV`/`JSON` en `./results`) en gráficos de alta resolución listos para incrustar en tus diapositivas:

```bash
python -m pip install -r requirements.txt # pandas, matplotlib
python scripts/plot_results.py
```
Los gráficos se exportarán a `results/charts/*.png`.

---

## 💡 Lo que el Benchmark no Dice (Demos en Vivo)

En `app-mvc-virtual` dispones de endpoints específicos diseñados para demos en vivo:

### 1. Pinning de Hilos (`/api/demo/pinning?mode=synchronized|reentrantlock&threads=64&sleepMs=200`)
- Lanza N hilos virtuales que duermen **dentro de un `synchronized`**, cada uno con su propio lock.
- Con JDK ≤ 23 cada hilo fijaba (*pin*) su carrier: el tiempo total crecía a ≈ `ceil(N / carriers) × sleepMs`.
- En **JDK 25 (JEP 491)** ya no se fija. Resultado medido con 2 carriers y 64 hilos: `wallMs=218` frente a `wallMsIfPinned=6400`, es decir, **NOT pinned**.
- El pinning **se mide** en todas las variantes con la métrica Micrometer `jvm.threads.virtual.pinned` (basada en JFR). El flag `-Djdk.tracePinnedThreads` se eliminó en JDK 24.

### 2. ThreadLocal a escala Loom (`/api/demo/threadlocal`)
- Un pool tradicional de 200 hilos con un `ThreadLocal` de 1 MB consume 200 MB.
- Con 100.000 hilos virtuales, el mismo código intentaría reservar 100 GB.

### 3. ScopedValue (`/api/demo/scopedvalue`)
- **Final en JDK 25 (JEP 506)**: valor inmutable con vida limitada al ámbito de la llamada, el sustituto recomendado de `ThreadLocal`.

> `StructuredTaskScope` sigue en **preview** en JDK 25 (nueva API `StructuredTaskScope.open()` / `Joiner`), por lo que no forma parte del código medido. Si se muestra en la charla, debe presentarse como "hacia dónde va Loom".

---

## 🔍 Explicación Técnica de los Resultados del Benchmark

### 1. Escenario I/O-Bound (`/api/aggregate`)
* **Platform Threads:** Colapsa rápidamente cuando las conexiones concurrentes superan el tamaño del pool de Tomcat (configurado a 50 hilos). Los nuevos requests entran en la cola de sockets del sistema operativo y los tiempos de respuesta p95/p99 se disparan por contención de hilos.
* **Virtual Threads vs WebFlux:** Ambos modelos tienen la capacidad teórica de escalar a miles de conexiones concurrentes. Virtual Threads suspende el hilo virtual en el carrier thread durante el bloqueo I/O de red (`SocketChannel`), mientras WebFlux utiliza el bucle de eventos no bloqueante de Netty. La literatura confirma un rendimiento prácticamente idéntico en este escenario.
* **⚠️ Advertencia de concurrencia descontrolada:** Virtual Threads puede generar una avalancha de requests downstream (efecto *stampede*) al no tener un límite natural de concurrencia como el pool de Platform Threads. Se recomienda aplicar el **patrón Semaphore** o un **Bulkhead** para controlar la concurrencia saliente cuando la infraestructura downstream tiene capacidad finita.
* **Veredicto (hipótesis, pendiente de confirmar con v2):** empate técnico en throughput entre VT y WebFlux cuando el downstream está correctamente dimensionado. En v1 **no** pudo comprobarse porque el cuello de botella fue WireMock (≈32 rps en las 3 variantes). Lo que sí mostró v1: sin bulkhead, Virtual Threads llegó a un 94% de errores rápidos contra un downstream saturado, mientras Platform (limitado a 50 hilos) y WebFlux se quedaron en ~4%. El perfil `mvc-virtual-bulkhead` de v2 cuantifica cuánto lo corrige el Semaphore.

---

### 2. Escenario CPU-Bound (`/api/compute`)
* **Comportamiento:** Las tres variantes quedan limitadas por los ciclos físicos de CPU disponibles, como predice la **Ley de Amdahl**. Sin embargo, WebFlux puede exhibir una **ventaja marginal de ~10-20% en throughput** gracias a que `Schedulers.parallel()` limita la concurrencia al número exacto de CPU cores, maximizando la afinidad de caché L1/L2 y minimizando el *context switching*. En contraste, Platform Threads (con pool de 50 hilos sobre 2 vCPUs) y Virtual Threads generan más contención de scheduling.
* **Razón:** Un hilo virtual ejecutando cálculo intensivo monopoliza su hilo carrier del sistema operativo sin ceder el control (*unmount*), reduciendo la concurrencia efectiva al número de núcleos físicos del hardware. La diferencia marginal de WebFlux se debe a su modelo de scheduler optimizado, no a que procese más instrucciones por ciclo.
* **Veredicto:** Ningún modelo de concurrencia puede fabricar ciclos de CPU adicionales; la solución para cargas CPU-intensivas es paralelismo por GPU/Workers o escalado horizontal. WebFlux puede mostrar una ligera ventaja por eficiencia de scheduling, pero no es un diferenciador decisivo.

---

### 3. Escenario DB-Pool (`/api/db-read`)
* **Comportamiento:** Aunque Virtual Threads permite crear 10,000 hilos concurrentes instantáneamente, el rendimiento queda limitado por el tamaño máximo del pool de conexiones a la base de datos (HikariCP `maximum-pool-size = 10`).
* **Efecto Embudo:** Los miles de hilos virtuales quedan bloqueados en `HikariPool.getConnection()`. Si bien no consumen memoria del sistema operativo para su pila (solo unos pocos kilobytes en Heap), la base de datos física sigue siendo el único cuello de botella.
* **Patrón Semaphore (Recomendado en producción):** Para evitar que miles de virtual threads se acumulen en la cola interna de HikariCP, se recomienda anteponer un `java.util.concurrent.Semaphore` como bulkhead de admisión. Esto permite aplicar *fail-fast* o *shed load* antes de llegar al pool de conexiones, protegiendo tanto al pool como a la base de datos.
* **Veredicto:** Aumentar hilos virtuales no incrementa la capacidad de una base de datos relacional tradicional.

---

### 4. Escenario Streaming SSE: ¿Por qué Virtual Threads se degrada frente a WebFlux?

> [!WARNING]
> **Esta sección es una hipótesis teórica, no un resultado medido.** En v1 Virtual Threads y WebFlux dieron resultados equivalentes en SSE (≈5,1 s frente a 5,0 s por stream, 0 errores, ambos limitados por el propio k6). Solo Platform Threads se degradó (≈17 s), por su límite de hilos. k6 no simula clientes lentos, así que el *backpressure* **no se ha medido**. Además, `emitter.send()` en MVC es una escritura bloqueante: con Loom, un cliente lento simplemente aparca el hilo virtual productor, lo que ya es un *backpressure* implícito y barato. Lo que MVC no ofrece es una señal declarativa de demanda (`request(n)`) ni operadores como drop, buffer o sample.

Hipótesis original (a validar con un cliente lento):

1. **Ausencia de Backpressure en Spring MVC (`SseEmitter`):**
   * En Spring MVC, `SseEmitter` utiliza un modelo puramente **Push**. El hilo virtual emite eventos al socket tan rápido como se generan (`emitter.send()`).
   * Si el cliente HTTP es lento (consumidor con red deficiente o procesamiento lento), el buffer de socket del sistema operativo se llena rápidamente.
   * `SseEmitter` continúa encolando eventos en memoria interna de la JVM, provocando una alta presión en la memoria Heap, pausas de Garbage Collection frecuentes y degradación del throughput global.
2. **Backpressure Nativo de Reactive Streams en WebFlux:**
   * Spring WebFlux implementa la especificación de **Reactive Streams** (`Flux.interval()`, `Mono`).
   * El modelo reactivo es conducido por la demanda del consumidor (**Pull/Demand-driven**): el servidor no genera ni despacha el siguiente evento hasta que el cliente emite una señal de demanda (`Subscription.request(n)`).
   * Si el cliente se detiene o ralentiza, el evento no se genera en memoria ni satura el buffer de salida.
3. **Mapeo de Recursos por Conexión de Larga Duración:**
   * En Virtual Threads, cada conexión SSE abierta retiene un hilo virtual en memoria y un contexto de socket durante toda la vida de la sesión (minutos u horas).
   * En WebFlux, miles de conexiones SSE abiertas son multiplexadas de forma asíncrona por **un único Event Loop de Netty** sobre unos pocos hilos del sistema operativo, requiriendo órdenes de magnitud menos memoria de retención.

> [!IMPORTANT]
> **Conclusión sobre Streaming:**  
> Si tu arquitectura requiere **eventos en tiempo real, WebSockets masivos, feeds de cotizaciones o Server-Sent Events (SSE)** con miles de clientes concurrentes de velocidad heterogénea, **Spring WebFlux sigue siendo la arquitectura superior y recomendada**. Para todo el resto de microservicios REST/CRUD, **Virtual Threads es la opción predilecta**.

---

## 📋 Matriz de Decisión: ¿Qué Elegir?

| Criterio | Spring MVC + Platform | Spring MVC + Virtual Threads | Spring WebFlux |
|:---|:---:|:---:|:---:|
| **Microservicios I/O típicos (REST/DB)** | 🟡 Aceptable hasta ~500 concurrentes | 🟢 **Excelente elección (Recomendado)** | 🟢 Excelente pero con sobrecoste cognitivo |
| **Simplicidad de código y depuración** | 🟢 Muy simple (Stack traces claros) | 🟢 **Muy simple (Código imperativo)** | 🔴 Complejo (Monads, reactive streams) |
| **Streaming / SSE (muchos streams concurrentes)** | 🔴 Limitado por el pool de hilos (medido en v1) | 🟢 Equivalente a WebFlux con clientes rápidos (medido en v1) | 🟢 Equivalente a VT con clientes rápidos (medido en v1) |
| **Streaming con clientes lentos / control de flujo declarativo** | 🔴 Hilo bloqueado por cliente | 🟡 Backpressure implícito (bloqueo barato), sin operadores de demanda | 🟢 Operadores de demanda (`request(n)`, drop/buffer/sample) — *no medido aún* |
| **Curva de Aprendizaje del Equipo** | 🟢 Nula | 🟢 **Nula (cero reescritura)** | 🔴 Alta |
| **Soporte de Librerías y Drivers** | 🟢 Universal (JDBC, JPA) | 🟢 **Universal (JDBC, JPA)** | 🟡 Limitado a ecosistema reactivo (R2DBC) |
