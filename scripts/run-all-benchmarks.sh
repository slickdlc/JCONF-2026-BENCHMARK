#!/usr/bin/env bash
# ==============================================================================
# Automated Benchmark Runner for:
# Virtual Threads vs WebFlux vs Platform Threads (Bash)
# Usage:
#   ./scripts/run-all-benchmarks.sh              # Uses Docker Compose (default)
#   ./scripts/run-all-benchmarks.sh --k8s        # Uses Kubernetes
#   ./scripts/run-all-benchmarks.sh k8s          # Uses Kubernetes
# ==============================================================================

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

ENGINE="docker"
TARGET="local"

for arg in "$@"; do
  if [[ "$arg" == "--k8s" || "$arg" == "-k8s" || "$arg" == "k8s" ]]; then
    ENGINE="k8s"
  fi
  if [[ "$arg" == "--gcp" || "$arg" == "-gcp" || "$arg" == "gcp" ]]; then
    TARGET="gcp"
    ENGINE="k8s"
  fi
done

SCENARIOS=("io-bound" "cpu-bound" "db-pool" "streaming-sse")
PROFILES=("mvc-platform" "mvc-virtual" "webflux")
PORTS=(8081 8082 8083)

mkdir -p results

LOAD_TESTS_DIR="load-tests/${TARGET}"

echo "=========================================================="
echo " Starting Full Benchmark Suite"
echo " Engine:      $ENGINE"
echo " Target Env:  $TARGET ($LOAD_TESTS_DIR)"
echo " Date:        $(date)"
echo " Profiles:    ${PROFILES[*]}"
echo " Scenarios:   ${SCENARIOS[*]}"
echo "=========================================================="

# 0. Maven build (only needed for local execution)
if [[ "$TARGET" == "local" ]]; then
  echo "Verifying Maven builds..."
  mvn package -DskipTests -q
fi

# 1. Base infrastructure setup
if [[ "$ENGINE" == "k8s" ]]; then
  command -v kubectl >/dev/null 2>&1 || { echo "kubectl is required for k8s engine"; exit 1; }

  if [[ "$TARGET" == "local" ]]; then
    IS_MINIKUBE=false
    if command -v minikube >/dev/null 2>&1 && minikube status 2>/dev/null | grep -q "Running"; then
      IS_MINIKUBE=true
    fi

    for PROFILE in "${PROFILES[@]}"; do
      IMG="benchmark-${PROFILE}:latest"
      echo "Building Docker image: $IMG..."
      docker build -t "$IMG" "app-${PROFILE}"
      if [[ "$IS_MINIKUBE" == "true" ]]; then
        echo "Loading $IMG into Minikube..."
        minikube image load "$IMG"
      fi
    done

    echo "Deploying shared infrastructure to Kubernetes (k8s/local)..."
    kubectl apply -f k8s/local/00-namespace.yaml
    kubectl apply -f k8s/local/01-postgres.yaml
    kubectl apply -f k8s/local/02-wiremock.yaml
    kubectl apply -f k8s/local/03-monitoring.yaml

    echo "Waiting for base infra rollout in K8s..."
    kubectl rollout status deployment/postgres -n benchmark --timeout=90s
    kubectl rollout status deployment/wiremock -n benchmark --timeout=90s
  else
    echo "Running tests against GKE cluster using isolated in-cluster runner (k6-runner)..."
    bash "${SCRIPT_DIR}/run-incluster-benchmarks.sh"
    exit 0
  fi
else
  echo "Starting shared infrastructure (wiremock, postgres, monitoring)..."
  docker compose up -d wiremock postgres prometheus grafana

  echo "Waiting for PostgreSQL & WireMock to be healthy..."
  sleep 10
fi

# 2. Iterate each profile isolated to prevent CPU contention
for i in "${!PROFILES[@]}"; do
  PROFILE="${PROFILES[$i]}"
  PORT="${PORTS[$i]}"
  APP_CONTAINER="app-${PROFILE}"
  PF_PID=""

  echo ""
  echo "----------------------------------------------------------"
  echo " [TESTING PROFILE]: $PROFILE on port $PORT ($ENGINE)"
  echo "----------------------------------------------------------"

  if [[ "$ENGINE" == "k8s" ]]; then
    echo "Deploying $APP_CONTAINER to Kubernetes (k8s/local)..."
    kubectl apply -f "k8s/local/app-${PROFILE}.yaml"
    kubectl rollout status "deployment/app-${PROFILE}" -n benchmark --timeout=120s

    echo "Forwarding svc/app-${PROFILE} to localhost:$PORT..."
    kubectl port-forward -n benchmark "svc/app-${PROFILE}" "${PORT}:${PORT}" >/dev/null 2>&1 &
    PF_PID=$!
    sleep 2
  else
    docker compose --profile "$PROFILE" up -d "$APP_CONTAINER"
  fi

  # Health check poll
  echo "Waiting for $PROFILE to report UP on http://localhost:$PORT/actuator/health..."
  READY=false
  for retry in $(seq 1 35); do
    if curl -sf "http://localhost:$PORT/actuator/health" | grep -q '"status":"UP"'; then
      READY=true
      echo "$PROFILE is ready and healthy!"
      break
    fi
    sleep 2
  done

  if [[ "$READY" != "true" ]]; then
    echo "Warning: Application did not report UP in time. Proceeding..."
  fi

  # Quick warm-up run (JIT compiler tier-4 compilation warmup)
  echo "Warming up JVM JIT compiler (10 VUs, 5s)..."
  if command -v k6 >/dev/null 2>&1; then
    k6 run --vus 10 --duration 5s --env TARGET_URL="http://localhost:$PORT" load-tests/scenario-io-bound.js > /dev/null 2>&1 || true
  else
    if [[ "$ENGINE" == "k8s" ]]; then
      docker run --rm --add-host=host.docker.internal:host-gateway -v "${ROOT_DIR}/load-tests:/load-tests" grafana/k6 run --vus 10 --duration 5s --env TARGET_URL="http://host.docker.internal:${PORT}" /load-tests/scenario-io-bound.js > /dev/null 2>&1 || true
    else
      docker run --rm --network 2026-11-22-slides_default -v "${ROOT_DIR}/load-tests:/load-tests" grafana/k6 run --vus 10 --duration 5s --env TARGET_URL="http://app-${PROFILE}:${PORT}" /load-tests/scenario-io-bound.js > /dev/null 2>&1 || true
    fi
  fi

  # Run all scenarios
  for SCENARIO in "${SCENARIOS[@]}"; do
    echo "  >> Running scenario: $SCENARIO against $PROFILE..."
    JSON_OUT="results/${SCENARIO}-${PROFILE}.json"
    CSV_OUT="results/${SCENARIO}-${PROFILE}.csv"

    if command -v k6 >/dev/null 2>&1; then
      k6 run \
        --env TARGET_URL="http://localhost:$PORT" \
        --out json="$JSON_OUT" \
        --out csv="$CSV_OUT" \
        "${LOAD_TESTS_DIR}/scenario-${SCENARIO}.js"
    else
      K6_SCRIPT="/load-tests/${TARGET}/scenario-${SCENARIO}.js"
      if [[ "$ENGINE" == "k8s" ]]; then
        docker run --rm \
          --add-host=host.docker.internal:host-gateway \
          -v "${ROOT_DIR}/load-tests:/load-tests" \
          -v "${ROOT_DIR}/results:/results" \
          grafana/k6 run \
          --env TARGET_URL="http://host.docker.internal:${PORT}" \
          --out json="/results/${SCENARIO}-${PROFILE}.json" \
          --out csv="/results/${SCENARIO}-${PROFILE}.csv" \
          "$K6_SCRIPT"
      else
        docker run --rm \
          --network 2026-11-22-slides_default \
          -v "${ROOT_DIR}/load-tests:/load-tests" \
          -v "${ROOT_DIR}/results:/results" \
          grafana/k6 run \
          --env TARGET_URL="http://app-${PROFILE}:${PORT}" \
          --out json="/results/${SCENARIO}-${PROFILE}.json" \
          --out csv="/results/${SCENARIO}-${PROFILE}.csv" \
          "$K6_SCRIPT"
      fi
    fi

    echo "  >> Cooldown 5s..."
    sleep 5
  done

  # Cleanup profile
  if [[ -n "$PF_PID" ]] && kill -0 "$PF_PID" 2>/dev/null; then
    kill "$PF_PID" 2>/dev/null || true
  fi

  if [[ "$ENGINE" == "k8s" ]]; then
    if [[ "$TARGET" == "local" ]]; then
      echo "Tearing down app-${PROFILE} from K8s..."
      kubectl delete -f "k8s/local/app-${PROFILE}.yaml" --ignore-not-found=true >/dev/null 2>&1 || true
    fi
  else
    echo "Stopping container $APP_CONTAINER..."
    docker compose --profile "$PROFILE" stop "$APP_CONTAINER"
  fi
done

echo ""
echo "=========================================================="
echo " All benchmarks finished! Results stored in ./results"
echo " Run 'python scripts/plot_results.py' to generate presentation charts."
echo "=========================================================="
