#!/usr/bin/env bash
# ==============================================================================
# Deploy shared infrastructure (PostgreSQL, WireMock, Prometheus, Grafana) on K8s
# Usage:
#   ./scripts/deploy-k8s-infra.sh           # Deploy
#   ./scripts/deploy-k8s-infra.sh --delete  # Tear down
# ==============================================================================

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

if [[ "${1:-}" == "--delete" || "${1:-}" == "-d" ]]; then
  echo "Tearing down benchmark namespace from Kubernetes..."
  kubectl delete namespace benchmark --ignore-not-found=true
  echo "Teardown complete."
  exit 0
fi

echo "=========================================================="
echo " Deploying Benchmark Infrastructure to Kubernetes"
echo " Namespace: benchmark"
echo "=========================================================="

kubectl apply -f k8s/local/00-namespace.yaml
kubectl apply -f k8s/local/01-postgres.yaml
kubectl apply -f k8s/local/02-wiremock.yaml
kubectl apply -f k8s/local/03-monitoring.yaml

echo "Waiting for PostgreSQL to be ready..."
kubectl rollout status deployment/postgres -n benchmark --timeout=90s

echo "Waiting for WireMock to be ready..."
kubectl rollout status deployment/wiremock -n benchmark --timeout=90s

echo "Waiting for Prometheus and Grafana..."
kubectl rollout status deployment/prometheus -n benchmark --timeout=90s
kubectl rollout status deployment/grafana -n benchmark --timeout=90s

echo "Kubernetes shared infrastructure is ready!"

