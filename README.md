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

El proyecto cuenta con dos conjuntos separados de manifiestos Kubernetes según el entorno de destino:

### 📁 Estructura de Manifiestos (`./k8s`)

1. **`k8s/local/` (Para Minikube, Kind o Docker Desktop K8s):**
   * Configurado con recursos reducidos (`250m - 500m` CPU, `256Mi - 512Mi` RAM) para permitir que los 7 microservicios corran cómodamente en una laptop sin saturar la máquina anfitriona.
2. **`k8s/gcp/` (Para Google Kubernetes Engine en la Nube):**
   * Configurado con recursos de alto rendimiento para instancias `c2-standard-4`:
     * **Apps (`app-*`):** `1000m` request / `2000m` (2 vCPUs) limit, `1024Mi` request / `2048Mi` (2 GiB) limit, JVM `-XX:+UseZGC -Xms512m -Xmx1536m`.
     * **WireMock:** `500m` request / `1500m` limit, `512Mi` / `1024Mi` (evita cuellos de botella al responder 240+ req/s concurrentes).
     * **PostgreSQL:** `500m` request / `1000m` limit, `512Mi` / `1024Mi` (mantiene todo el dataset en memoria caché).
     * **Prometheus & Grafana:** `250m` / `500m` CPU, `256Mi` / `512Mi` RAM.

### Manifiestos incluidos en cada directorio:
- `00-namespace.yaml`: Namespace dedicado `benchmark`.
- `01-postgres.yaml`: PostgreSQL 17 con `init.sql` precargado (1,000 registros).
- `02-wiremock.yaml`: WireMock 3.10 con los mocks downstream preconfigurados.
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

## 🔍 Explicación Técnica de los Resultados del Benchmark

### 1. Escenario I/O-Bound (`/api/aggregate`)
* **Platform Threads:** Colapsa rápidamente cuando las conexiones concurrentes superan el tamaño del pool de Tomcat (por defecto 200). Los nuevos requests entran en la cola de sockets del sistema operativo y los tiempos de respuesta p95/p99 se disparan por contención de hilos.
* **Virtual Threads vs WebFlux:** Ambos alcanzan un rendimiento prácticamente idéntico. Virtual Threads suspende el hilo virtual en el carrier thread durante el bloqueo I/O de red (`SocketChannel`), mientras WebFlux utiliza el bucle de eventos no bloqueante de Netty.
* **Veredicto:** **Empate técnico en throughput.** Virtual Threads gana por simplicidad extrema de código, manteniendo el estilo imperativo y stack traces secuenciales.

---

### 2. Escenario CPU-Bound (`/api/compute`)
* **Comportamiento:** Las tres variantes muestran casi exactamente el mismo rendimiento y throughput.
* **Razón (Ley de Amdahl):** Cuando una tarea consume 100% CPU física (hashing SHA-256), ningún modelo de concurrencia puede fabricar ciclos de procesamiento adicionales. Un hilo virtual ejecutando cálculo intensivo monopoliza su hilo carrier del sistema operativo sin ceder el control (*unmount*), reduciendo la concurrencia efectiva al número de núcleos físicos del hardware.
* **Veredicto:** Ni Virtual Threads ni WebFlux ayudan en tareas CPU-intensivas; aquí la solución es paralelismo por GPU/Workers o escalado horizontal.

---

### 3. Escenario DB-Pool (`/api/db-read`)
* **Comportamiento:** Aunque Virtual Threads permite crear 10,000 hilos concurrentes instantáneamente, el rendimiento queda limitado por el tamaño máximo del pool de conexiones a la base de datos (ej. HikariCP `maximum-pool-size = 20`).
* **Efecto Embudo:** Los miles de hilos virtuales quedan bloqueados en `HikariPool.getConnection()`. Si bien no consumen memoria del sistema operativo para su pila (solo unos pocos kilobytes en Heap), la base de datos física sigue siendo el único cuello de botella.
* **Veredicto:** Aumentar hilos virtuales no incrementa la capacidad de una base de datos relacional tradicional.

---

### 4. Escenario Streaming SSE: ¿Por qué Virtual Threads se degrada frente a WebFlux?

Este es el hallazgo más crítico de la comparativa: **en streaming de eventos continuos (SSE) o WebSocket con clientes lentos, WebFlux supera con creces a Virtual Threads.**

¿A qué se debe esto?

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
| **Streaming / SSE con Clientes Lentos** | 🔴 Ineficiente | 🟡 Bueno, pero sin backpressure automático | 🟢 **Líder absoluto (Backpressure nativo)** |
| **Curva de Aprendizaje del Equipo** | 🟢 Nula | 🟢 **Nula (cero reescritura)** | 🔴 Alta |
| **Soporte de Librerías y Drivers** | 🟢 Universal (JDBC, JPA) | 🟢 **Universal (JDBC, JPA)** | 🟡 Limitado a ecosistema reactivo (R2DBC) |
