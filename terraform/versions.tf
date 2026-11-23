terraform {
  # Terraform 1.17.x is current; 1.12+ is the oldest line still receiving fixes.
  required_version = ">= 1.12.0"

  required_providers {
    google = {
      source = "hashicorp/google"
      # 8.x is the supported major. 6.x is two majors behind (no 7.x/8.x guide changes
      # affect the resources used here: network, subnet, router/NAT, GKE, IAM, AR).
      version = "~> 8.12"
    }
  }
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

