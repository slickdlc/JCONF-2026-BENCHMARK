resource "google_container_cluster" "primary" {
  name     = var.cluster_name
  location = var.zone # Zonal cluster ensures zero cross-zone latency jitter for benchmark accuracy

  # No default node pool (GKE 1.36.4+ way: initial_node_count = 0 instead of the
  # deprecated remove_default_node_pool). Nodes come from the dedicated pool below.
  initial_node_count = 0

  network    = google_compute_network.vpc.id
  subnetwork = google_compute_subnetwork.subnet.id

  # VPC-native cluster with secondary ranges
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # Private nodes with public control plane endpoint (enables simple kubectl access)
  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
    master_ipv4_cidr_block  = "172.16.0.0/28"
  }

  workload_identity_config {
    workload_pool = "${var.project_id}.svc.id.goog"
  }

  # Disable HPA to prevent autoscaling jitter during performance benchmarks
  addons_config {
    http_load_balancing {
      disabled = false
    }
    horizontal_pod_autoscaling {
      disabled = true
    }
  }

  # Release channel: Regular for stable GKE version
  release_channel {
    channel = "REGULAR"
  }

  # Freeze upgrades (control plane AND nodes) for the benchmark campaign: an
  # upgrade between runs would change kernel/containerd/kubelet and invalidate
  # comparisons. NO_UPGRADES exclusions are limited to 30 days by GKE.
  maintenance_policy {
    daily_maintenance_window {
      start_time = "03:00"
    }
    maintenance_exclusion {
      exclusion_name = "benchmark-campaign-freeze"
      start_time     = var.campaign_freeze_start
      end_time       = timeadd(var.campaign_freeze_start, "720h")
      exclusion_options {
        scope = "NO_UPGRADES"
      }
    }
  }

  deletion_protection = false

  lifecycle {
    ignore_changes = [
      initial_node_count
    ]
  }
}

# Dedicated worker node pool optimized for benchmark reproducibility
resource "google_container_node_pool" "benchmark_pool" {
  name       = "benchmark-pool"
  location   = var.zone
  cluster    = google_container_cluster.primary.name
  node_count = var.node_count

  node_config {
    machine_type = var.machine_type
    disk_size_gb = var.disk_size_gb
    disk_type    = var.disk_type

    # Container-Optimized OS with containerd (GKE default; stated explicitly).
    image_type = "COS_CONTAINERD"

    # Required by C4/C4D (and recommended for all series): Google Virtual NIC.
    gvnic {
      enabled = true
    }

    service_account = google_service_account.gke_node_sa.email
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]

    labels = {
      role        = "benchmark-runner"
      environment = "performance-test"
    }

    metadata = {
      disable-legacy-endpoints = "true"
    }

    workload_metadata_config {
      mode = "GKE_METADATA"
    }

    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }

  # GKE requires auto_upgrade=true for clusters enrolled in a release channel.
  # Version stability during a campaign is guaranteed instead by the maintenance
  # exclusion on the cluster (see maintenance_policy in google_container_cluster).
  management {
    auto_repair  = true
    auto_upgrade = true
  }
}

