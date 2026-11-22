resource "google_artifact_registry_repository" "benchmark_repo" {
  location      = var.region
  repository_id = var.artifact_repo_name
  description   = "Docker repository for CNCF benchmark application images"
  format        = "DOCKER"
}

