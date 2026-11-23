#!/usr/bin/env bash
# ==============================================================================
# In-Cluster Automated Benchmark Runner (GKE Standard)
# Eliminates WAN latency and port-forward bottlenecks by running k6 directly
# inside the GKE cluster network, with strict pod isolation (noisy neighbor free).
# ==============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
cd "${ROOT_DIR}"

echo "=========================================================="
echo " In-Cluster GKE Benchmark Runner (Zero-WAN, Fully Isolated)"
echo "=========================================================="

# 1. Ensure k6-scripts configmap and k6-runner deployment exist
echo "Updating k6-scripts ConfigMap from load-tests/gcp/..."
kubectl create configmap k6-scripts --from-file=load-tests/gcp/ -n benchmark --dry-run=client -o yaml | kubectl apply -f -

echo "Ensuring k6-runner is deployed in GKE..."
kubectl apply -f k8s/gcp/04-k6-runner.yaml
kubectl rollout status deployment/k6-runner -n benchmark --timeout=90s

K6_POD=$(kubectl get pods -n benchmark -l app=k6-runner -o jsonpath='{.items[0].metadata.name}' | tr -d '[:space:]')
if [[ -z "${K6_POD}" ]]; then
    echo "Error: k6-runner pod not found in namespace benchmark." >&2
    exit 1
fi
echo "k6-runner pod is ready: ${K6_POD}"

kubectl exec -n benchmark "${K6_POD}" -- sh -c "mkdir -p /results && rm -f /results/*.csv /results/*.json"

mkdir -p results

PROFILES=("mvc-platform:8081" "mvc-virtual:8082" "webflux:8083")
SCENARIOS=("io-bound" "cpu-bound" "db-pool" "streaming-sse")

for ENTRY in "${PROFILES[@]}"; do
    PROFILE="${ENTRY%%:*}"
    PORT="${ENTRY##*:}"

    echo ""
    echo "=========================================================="
    echo " [ISOLATED BENCHMARK]: ${PROFILE} (Cluster Internal)"
    echo "=========================================================="

    for OTHER_ENTRY in "${PROFILES[@]}"; do
        OTHER="${OTHER_ENTRY%%:*}"
        if [[ "${OTHER}" != "${PROFILE}" ]]; then
            echo "  -> Isolating: Scaling down app-${OTHER} to 0..."
            kubectl scale deployment "app-${OTHER}" --replicas=0 -n benchmark
        fi
    done

    echo "  -> Scaling up active target app-${PROFILE} to 1..."
    kubectl scale deployment "app-${PROFILE}" --replicas=1 -n benchmark
    kubectl rollout status "deployment/app-${PROFILE}" -n benchmark --timeout=120s

    echo "  -> Verifying health on http://app-${PROFILE}:${PORT}/actuator/health..."
    for i in {1..30}; do
        if kubectl exec -n benchmark "${K6_POD}" -- wget -qO- --timeout=2 "http://app-${PROFILE}:${PORT}/actuator/health" 2>/dev/null | grep -q '"status":"UP"'; then
            echo "  -> app-${PROFILE} is UP and healthy!"
            break
        fi
        sleep 2
    done

    echo "  -> Warming up JIT compiler inside GKE (10 VUs, 10s)..."
    kubectl exec -n benchmark "${K6_POD}" -- k6 run --vus 10 --duration 10s --env TARGET_URL="http://app-${PROFILE}:${PORT}" /load-tests/scenario-io-bound.js >/dev/null 2>&1 || true

    for SCENARIO in "${SCENARIOS[@]}"; do
        echo ""
        echo "  >> Running scenario: ${SCENARIO} against ${PROFILE} inside cluster..."
        kubectl exec -n benchmark "${K6_POD}" -- k6 run \
            --env TARGET_URL="http://app-${PROFILE}:${PORT}" \
            --out csv="/results/${SCENARIO}-${PROFILE}.csv" \
            --out json="/results/${SCENARIO}-${PROFILE}.json" \
            "/load-tests/scenario-${SCENARIO}.js"
        
        echo "  >> Completed scenario: ${SCENARIO} for ${PROFILE}. Cooldown 10s..."
        sleep 10
    done

    echo "  -> Finished testing ${PROFILE}. Scaling down to 0..."
    kubectl scale deployment "app-${PROFILE}" --replicas=0 -n benchmark
    sleep 5
done

echo ""
echo "Restoring all application deployments to 1 replica..."
kubectl scale deployment app-mvc-platform app-mvc-virtual app-webflux --replicas=1 -n benchmark

echo "Copying benchmark results from k6-runner pod to ./results..."
kubectl cp "benchmark/${K6_POD}:/results" "./results"

echo "Running chart generation and summary..."
python3 scripts/plot_results.py || true
python3 scripts/summarize_results.py || true

echo "Done!"

