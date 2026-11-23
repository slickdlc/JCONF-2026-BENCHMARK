#!/usr/bin/env bash
# ==============================================================================
# Run a single scenario against a specific profile (Bash)
# Usage:
#   ./scripts/run-single.sh [mvc-platform|mvc-virtual|webflux] [io-bound|...] [docker|k8s]
#   ./scripts/run-single.sh mvc-virtual io-bound --k8s
# ==============================================================================

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

PROFILE="${1:-mvc-platform}"
SCENARIO="${2:-io-bound}"
ENGINE="${3:-docker}"
TARGET="local"

for arg in "$@"; do
  if [[ "$arg" == "--k8s" || "$arg" == "-k8s" ]]; then
    ENGINE="k8s"
  fi
  if [[ "$arg" == "--gcp" || "$arg" == "-gcp" ]]; then
    TARGET="gcp"
    ENGINE="k8s"
  fi
done

case "$PROFILE" in
  mvc-platform) PORT=8081 ;;
  mvc-virtual)  PORT=8082 ;;
  webflux)      PORT=8083 ;;
  *) echo "Unknown profile: $PROFILE. Options: mvc-platform, mvc-virtual, webflux"; exit 1 ;;
esac

LOAD_TESTS_DIR="load-tests/${TARGET}"

echo "=========================================================="
echo " Running Single Benchmark Scenario"
echo " Profile:     $PROFILE (Port: $PORT)"
echo " Scenario:    $SCENARIO"
echo " Target Env:  $TARGET ($LOAD_TESTS_DIR)"
echo " Engine:      $ENGINE"
echo "=========================================================="

# 1. Build JAR if not present (only in local)
if [[ "$TARGET" == "local" ]]; then
  TARGET_JAR="app-${PROFILE}/target/app-${PROFILE}-1.0.0-SNAPSHOT.jar"
  if [[ ! -f "$TARGET_JAR" ]]; then
    echo "Building JAR for $PROFILE with Maven..."
    mvn package -DskipTests -pl "app-${PROFILE}" -am -q
  fi
fi

PF_PID=""
cleanup() {
  if [[ -n "$PF_PID" ]] && kill -0 "$PF_PID" 2>/dev/null; then
    echo "Terminating kubectl port-forward (PID: $PF_PID)..."
    kill "$PF_PID" 2>/dev/null || true
  fi
}
trap cleanup EXIT

if [[ "$ENGINE" == "k8s" ]]; then
  command -v kubectl >/dev/null 2>&1 || { echo "kubectl is required for k8s engine"; exit 1; }

  if [[ "$TARGET" == "local" ]]; then
    IMAGE_NAME="benchmark-${PROFILE}:latest"
    echo "Building Docker image: $IMAGE_NAME..."
    docker build -t "$IMAGE_NAME" "app-${PROFILE}"

    if command -v minikube >/dev/null 2>&1 && minikube status 2>/dev/null | grep -q "Running"; then
      echo "Minikube detected. Loading $IMAGE_NAME into Minikube cluster..."
      minikube image load "$IMAGE_NAME"
    fi

    echo "Deploying K8s base infrastructure (k8s/local)..."
    kubectl apply -f k8s/local/00-namespace.yaml
    kubectl apply -f k8s/local/01-postgres.yaml
    kubectl apply -f k8s/local/02-wiremock.yaml
    kubectl apply -f k8s/local/03-monitoring.yaml

    echo "Waiting for base infra rollout..."
    kubectl rollout status deployment/postgres -n benchmark --timeout=60s
    kubectl rollout status deployment/wiremock -n benchmark --timeout=60s

    echo "Deploying app-${PROFILE} to K8s (k8s/local)..."
    kubectl apply -f "k8s/local/app-${PROFILE}.yaml"
    kubectl rollout status "deployment/app-${PROFILE}" -n benchmark --timeout=120s
  else
    echo "Connecting to existing app-${PROFILE} on GKE cluster..."
  fi

  echo "Port-forwarding svc/app-${PROFILE} to localhost:$PORT..."
  kubectl port-forward -n benchmark "svc/app-${PROFILE}" "${PORT}:${PORT}" >/dev/null 2>&1 &
  PF_PID=$!
  sleep 2
else
  echo "Ensuring infra is running via Docker Compose..."
  docker compose up -d wiremock postgres prometheus grafana

  echo "Building and starting app-${PROFILE} via Docker Compose..."
  docker compose --profile "$PROFILE" up -d --build "app-${PROFILE}"
fi

# 2. Wait for /actuator/health to report UP
echo "Waiting for application to be ready (polling http://localhost:$PORT/actuator/health)..."
READY=false
for i in $(seq 1 35); do
  if curl -sf "http://localhost:$PORT/actuator/health" | grep -q '"status":"UP"'; then
    READY=true
    echo "Application is UP on port $PORT!"
    break
  fi
  sleep 2
done

if [[ "$READY" != "true" ]]; then
  echo "Warning: Application did not report UP in time. Proceeding..."
fi

# 3. Run k6
mkdir -p results
JSON_OUT="results/${SCENARIO}-${PROFILE}.json"
CSV_OUT="results/${SCENARIO}-${PROFILE}.csv"

echo "Running k6 test: $SCENARIO against $PROFILE on port $PORT..."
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

echo "Done! Output saved to $JSON_OUT and $CSV_OUT"
