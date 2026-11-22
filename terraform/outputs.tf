output "cluster_name" {
  description = "The name of the GKE cluster."
  value       = google_container_cluster.primary.name
}

output "cluster_endpoint" {
  description = "The IP address of the GKE cluster control plane."
  value       = google_container_cluster.primary.endpoint
}

output "cluster_zone" {
  description = "The zone where the cluster is running."
  value       = var.zone
}

output "artifact_registry_repo" {
  description = "Full URL of the Google Artifact Registry repository."
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${var.artifact_repo_name}"
}

output "get_credentials_command" {
  description = "Command to configure kubectl authentication to this GKE cluster."
  value       = "gcloud container clusters get-credentials ${google_container_cluster.primary.name} --zone ${var.zone} --project ${var.project_id}"
}

output "configure_docker_command" {
  description = "Command to authenticate Docker to the Google Artifact Registry."
  value       = "gcloud auth configure-docker ${var.region}-docker.pkg.dev"
}

