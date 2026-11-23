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
  description = "Machine type for the benchmark node pool. Current-generation 'c4-standard-4' (Intel Xeon 6 / Granite Rapids) by default; 'c4d-standard-4' (AMD EPYC Turin) is the AMD equivalent. C2 is a previous generation and should not be used for new benchmarks. C4/C4D require Hyperdisk boot disks and gVNIC (both configured in gke.tf)."
  type        = string
  default     = "c4-standard-4"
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
  description = "Boot disk type for worker nodes. C4/C4D only support Hyperdisk: use 'hyperdisk-balanced'. (pd-ssd only works with older series such as C2/N2.)"
  type        = string
  default     = "hyperdisk-balanced"
}

variable "campaign_freeze_start" {
  description = "RFC3339 start of the 30-day NO_UPGRADES maintenance exclusion that freezes GKE versions during the benchmark campaign (set it to the day you provision the cluster)."
  type        = string
  default     = "2026-11-23T00:00:00Z"
}

variable "artifact_repo_name" {
  description = "Name of the Google Artifact Registry Docker repository."
  type        = string
  default     = "benchmark-images"
}

