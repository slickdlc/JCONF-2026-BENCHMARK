variable "project_id" {
  description = "GCP Project ID where the benchmark infrastructure will be provisioned."
  type        = string
}

variable "region" {
  description = "GCP Region for all resources (e.g. us-central1)."
  type        = string
  default     = "us-central1"
}

variable "zone" {
  description = "GCP Zone for single-zone GKE cluster (avoids cross-zone latency jitter in benchmarks)."
  type        = string
  default     = "us-central1-a"
}

variable "cluster_name" {
  description = "Name of the GKE cluster."
  type        = string
  default     = "benchmark-gke"
}

variable "machine_type" {
  description = "Machine type for the benchmark node pool. 'c2-standard-4' (Compute-Optimized, 3.8 GHz all-core turbo) or 'n2-standard-4' is strongly recommended to eliminate hypervisor CPU throttling / noisy neighbors."
  type        = string
  default     = "c2-standard-4"
}

variable "node_count" {
  description = "Number of worker nodes in the cluster. 2 nodes allows running shared infra (Postgres, Wiremock, Prometheus) on node 1 and the benchmark target app on node 2 with complete CPU isolation."
  type        = number
  default     = 2
}

variable "disk_size_gb" {
  description = "Size of the root disk for worker nodes in GB."
  type        = number
  default     = 50
}

variable "disk_type" {
  description = "Disk type for worker nodes (pd-ssd or pd-balanced)."
  type        = string
  default     = "pd-ssd"
}

variable "artifact_repo_name" {
  description = "Name of the Google Artifact Registry Docker repository."
  type        = string
  default     = "benchmark-images"
}

