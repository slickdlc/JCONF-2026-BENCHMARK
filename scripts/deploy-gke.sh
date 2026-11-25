#!/usr/bin/env bash
# ==============================================================================
# Deploy Benchmark Infrastructure & Apps to GKE
# Usage:
#   ./scripts/deploy-gke.sh "my-gcp-project-id" [us-central1] [benchmark-images] [all|profile]
#   ./scripts/deploy-gke.sh "my-gcp-project-id" --delete
# ==============================================================================

set -euo pipefail

PROJECT_ID="${1:?Error: GCP Project ID is required as first argument}"

if [[ "${2:-}" == "--delete" || "${1:-}" == "--delete" ]]; then
  echo "Tearing down benchmark namespace from GKE..."
  kubectl delete namespace benchmark --ignore-not-found=true
  echo "Teardown complete."
  exit 0
fi

REGION="${2:-us-central1}"
REPO="${3:-benchmark-images}"
PROFILE="${4:-all}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# Immutable image tag pushed by push-images-gke.sh (defaults to git short SHA).
# For an incremental run (BASELINE=...) use the BASELINE tag (e.g. TAG=ce2a108) so
# the exact same images are measured: only K8s manifests changed, not the code.
TAG="${TAG:-$(git rev-parse --short HEAD)}"

REGISTRY_URL="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPO}"

# 0. Node isolation: first node = System Under Test, the rest = infra.
mapfile -t NODES < <(kubectl get nodes -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')
if (( ${#NODES[@]} < 2 )); then
  echo "Need at least 2 nodes (1 SUT + 1 infra) for isolated benchmarks. Found ${#NODES[@]}." >&2
  exit 1
fi
echo "Labelling ${NODES[0]} as bench-role=sut; others as bench-role=infra"
kubectl label node "${NODES[0]}" bench-role=sut --overwrite >/dev/null
for n in "${NODES[@]:1}"; do kubectl label node "$n" bench-role=infra --overwrite >/dev/null; done

echo "=========================================================="
echo " Deploying Benchmark Infrastructure to GKE"
echo " Image Registry: $REGISTRY_URL"
echo "=========================================================="

# 1. Shared base infra
echo "Applying shared base infra (PostgreSQL, WireMock, Monitoring) from k8s/gcp..."
kubectl apply -f k8s/gcp/00-namespace.yaml
kubectl apply -f k8s/gcp/01-postgres.yaml
kubectl apply -f k8s/gcp/02-wiremock.yaml
kubectl apply -f k8s/gcp/03-monitoring.yaml

echo "Waiting for PostgreSQL & WireMock rollout in GKE..."
kubectl rollout status deployment/postgres -n benchmark --timeout=120s
kubectl rollout status deployment/wiremock -n benchmark --timeout=120s
# Prometheus reads prometheus.yml (ConfigMap subPath) only at start-up: restart it
# so scrape-target changes (e.g. management port 8090) take effect.
kubectl rollout restart deployment/prometheus -n benchmark >/dev/null
kubectl rollout status deployment/prometheus -n benchmark --timeout=120s

# 2. Deploy target applications with remote image registry prefix
if [[ "$PROFILE" == "all" ]]; then
  TARGETS=("mvc-platform" "mvc-virtual" "webflux")
else
  TARGETS=("$PROFILE")
fi

for t in "${TARGETS[@]}"; do
  echo ""
  echo "Deploying app-$t to GKE with image from Artifact Registry (k8s/gcp)..."
  REMOTE_IMAGE="${REGISTRY_URL}/benchmark-${t}:${TAG}"
  if ! gcloud artifacts docker images describe "${REMOTE_IMAGE}" >/dev/null 2>&1; then
    echo "Image ${REMOTE_IMAGE} not found. Run ./scripts/push-images-gke.sh first." >&2; exit 1
  fi
  sed "s|image: benchmark-${t}:latest|image: ${REMOTE_IMAGE}|g" "k8s/gcp/app-${t}.yaml" | kubectl apply -f -
  # SUT node fits ONE app at a time: park at 0, the runner scales one by one.
  kubectl scale "deployment/app-${t}" --replicas=0 -n benchmark >/dev/null
done

echo ""
echo "=========================================================="
echo " All benchmark services are running and healthy on GKE!"
echo "=========================================================="

