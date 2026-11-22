# 🔬 Benchmark: Virtual Threads vs WebFlux vs Platform Threads en Spring Boot

> Repositorio de código y suite de benchmarks para la conferencia:  
> **"¿Todavía necesitas programación reactiva? Virtual Threads vs WebFlux en Spring Boot, con datos reales"**

---

## 📋 Resumen del Proyecto

Este laboratorio compara de manera empírica, reproducible y bajo aislamiento de recursos las 3 arquitecturas de concurrencia líderes en el ecosistema Java / Spring Boot:

1. **`app-mvc-platform`**: Spring Boot MVC tradicional con pool de Platform Threads (Tomcat por defecto con 200 hilos del sistema operativo).
2. **`app-mvc-virtual`**: Spring Boot MVC impulsado por **Virtual Threads (Project Loom)** con Structured Concurrency (`StructuredTaskScope`).
3. **`app-webflux`**: Spring Boot WebFlux totalmente no bloqueante con Netty, Project Reactor (`Mono`/`Flux`) y R2DBC.

---

## 🏗️ Arquitectura de la Suite

```
                     ┌──────────────────────────────────────────────┐
                     │          k6 Load Testing Engine              │
                     │       (ramping-vus: 10 -> 30 -> 80)          │
                     └──────────────────────┬───────────────────────┘
                                            │ HTTP / SSE
                    ┌───────────────────────┴───────────────────────┐
                    │                                               │
             (Port 8081)                       (Port 8082)     (Port 8083)
         ┌───────────────────┐             ┌─────────────────┐ ┌──────────────┐
         │ app-mvc-platform  │             │ app-mvc-virtual │ │ app-webflux  │
         │ (Platform Threads)│             │ (Virtual Threads│ │  (Reactor /  │
         │   Tomcat max=50   │             │  + Loom JEP 491)│ │    Netty)    │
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

## 🎯 Escenarios de Prueba (k6)

| Escenario | Endpoint | Tipo de Carga | Qué se Evalúa |
|:---|:---|:---|:---|
| **1. I/O-Bound** | `/api/aggregate` | 3 llamadas HTTP downstream concurrentes (100ms, 200ms, 300ms) | Capacidad de paralelizar I/O sin saturar hilos del SO ni acumular latencia en cola. |
| **2. CPU-Bound** | `/api/compute` | 10,000 iteraciones de SHA-256 por petición | Demuestra que en CPU intensiva ningún modelo hace magia: la CPU física es el límite. |
| **3. DB Connection Pool** | `/api/db-read` | Consultas PostgreSQL con pool acotado (HikariCP / R2DBC max = 20) | Revela el "efecto embudo": cómo miles de virtual threads esperan conexiones en HikariCP. |
| **4. Streaming & SSE** | `/api/stream` | Emisión continua de 500 eventos por conexión | Comportamiento con clientes lentos y retención de backpressure nativo. |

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

Todos los scripts y manifiestos soportan ejecución nativa sobre Kubernetes (Minikube, Kind, Docker Desktop K8s o clúster remoto):

### Manifiestos incluidos en `./k8s`:
- `00-namespace.yaml`: Namespace dedicado `benchmark`.
- `01-postgres.yaml`: PostgreSQL 17 con `init.sql` precargado (1,000 registros) y límites acotados.
- `02-wiremock.yaml`: WireMock 3.10 con los mocks downstream preconfigurados.
- `03-monitoring.yaml`: Prometheus + Grafana con dashboards de métricas preconfigurados.
- `app-mvc-platform.yaml`, `app-mvc-virtual.yaml`, `app-webflux.yaml`: Despliegues con aislamiento de CPU (500m) y memoria (384Mi).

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
- **Node Pool Dedicado (`c2-standard-4`):** Instancias *Compute-Optimized* con 3.8 GHz all-core turbo. Garantizan núcleos físicos dedicados y eliminan el estrangulamiento por *noisy neighbors* en hipervisores compartidos.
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
| **2 Nodos `c2-standard-4`** | 8 vCPUs (3.8 GHz turbo) + 32 GB RAM total | **~$0.42 USD / hora** |
| **Almacenamiento (Discos SSD)** | 2 x 50 GB `pd-ssd` (100 GB total) | **~$0.02 USD / hora** |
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
machine_type = "c2-standard-4"
node_count   = 2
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
El script compila los JARs con Maven, construye las imágenes Docker locales y las sube autenticado a Google Artifact Registry:
```powershell
# En Windows PowerShell:
.\scripts\push-images-gke.ps1 -ProjectId "TU_PROJECT_ID"

# En Linux/macOS:
./scripts/push-images-gke.sh "TU_PROJECT_ID"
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

#### Paso 5: Ejecutar los Benchmarks contra GKE
Puedes correr escenarios individuales o la suite completa contra el clúster en la nube:
```powershell
# Probar un escenario individual (ej. Virtual Threads en I/O-Bound):
.\scripts\run-single.ps1 mvc-virtual io-bound -K8s

# O correr la suite completa con aislamiento automático por variante:
.\scripts\run-all-benchmarks.ps1 -K8s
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

### 1. Pinning de Hilos (`/api/demo/pinning`)
- En JDK 21, bloquear un hilo virtual dentro de un bloque `synchronized` bloquea el carrier thread.
- En **JDK 24+ (JEP 491)**, `synchronized` fue rediseñado en la JVM para soportar unmount de virtual threads.
- Ejecuta con `-Djdk.tracePinnedThreads=full` para visualizarlo.

### 2. ThreadLocal Leak & Memory Overhead (`/api/demo/threadlocal`)
- Un pool tradicional de 200 hilos con un `ThreadLocal` de 1MB consume 200MB.
- Con 100,000 virtual threads, el mismo código intentaría alojar 100GB, provocando un rápido OutOfMemoryError.
- **Solución recomendada:** Adoptar `ScopedValue` (JEP 446 / 481).

---

## 📋 Matriz de Decisión: ¿Qué Elegir?

| Criterio | Spring MVC + Platform | Spring MVC + Virtual Threads | Spring WebFlux |
|:---|:---:|:---:|:---:|
| **Microservicios I/O típicos (REST/DB)** | 🟡 Aceptable hasta ~500 concurrentes | 🟢 **Excelente elección (Recomendado)** | 🟢 Excelente pero con sobrecoste cognitivo |
| **Simplicidad de código y depuración** | 🟢 Muy simple (Stack traces claros) | 🟢 **Muy simple (Código imperativo)** | 🔴 Complejo (Monads, reactive streams) |
| **Streaming / SSE con Clientes Lentos** | 🔴 Ineficiente | 🟡 Bueno, pero sin backpressure automático | 🟢 **Líder absoluto (Backpressure nativo)** |
| **Curva de Aprendizaje del Equipo** | 🟢 Nula | 🟢 **Nula (cero reescritura)** | 🔴 Alta |
| **Soporte de Librerías y Drivers** | 🟢 Universal (JDBC, JPA) | 🟢 **Universal (JDBC, JPA)** | 🟡 Limitado a ecosistema reactivo (R2DBC) |
