#!/usr/bin/env bash
# ==============================================================================
# Build & Push Benchmark Images to Google Artifact Registry (GKE)
# Usage:
#   ./scripts/push-images-gke.sh "my-gcp-project-id" [us-central1] [benchmark-images]
# ==============================================================================

set -euo pipefail

PROJECT_ID="${1:?Error: GCP Project ID is required as first argument}"
REGION="${2:-us-central1}"
REPO="${3:-benchmark-images}"

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

REGISTRY_URL="${REGION}-docker.pkg.dev/${PROJECT_ID}/${REPO}"

echo "=========================================================="
echo " Building & Pushing Images to Google Artifact Registry"
echo " Target Registry: $REGISTRY_URL"
echo "=========================================================="

# 1. Configure Docker auth
gcloud auth configure-docker "${REGION}-docker.pkg.dev" --quiet

# 2. Maven build
echo "Verifying Maven builds..."
mvn package -DskipTests -q

VARIANTS=("mvc-platform" "mvc-virtual" "webflux")

for v in "${VARIANTS[@]}"; do
  LOCAL_TAG="benchmark-${v}:latest"
  REMOTE_TAG="${REGISTRY_URL}/benchmark-${v}:latest"

  echo ""
  echo "Building Docker image for $v..."
  docker build -t "$LOCAL_TAG" "app-$v"

  echo "Tagging as $REMOTE_TAG..."
  docker tag "$LOCAL_TAG" "$REMOTE_TAG"

  echo "Pushing $REMOTE_TAG..."
  docker push "$REMOTE_TAG"
done

echo ""
echo "=========================================================="
echo " All images successfully pushed to Google Artifact Registry!"
echo "=========================================================="

