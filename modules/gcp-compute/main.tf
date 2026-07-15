# GCP app/data hosts — parity with modules/aws-compute (§7.3 + §14 cost controls).
# e2-micro (free-tier eligible in us-west1/central1/east1), pd-standard, NO public
# IP (telemetry is read via the Monitoring API; private reach is via the NVA).
# A start/stop resource policy is the cost safety net = the AWS EventBridge stop.

variable "name_prefix" { type = string }
variable "region" { type = string }
variable "zone" { type = string }
variable "subnet_id" { type = string }
variable "app_private_ip" { type = string }  # 10.62.10.10
variable "data_private_ip" { type = string } # 10.62.10.30
variable "machine_type" {
  type    = string
  default = "e2-micro"
}
# Auto-stop schedule (cron, UTC) — the cost net. Hosts are started on demand for
# test windows and stopped nightly. Parity with aws-compute auto_stop_schedule.
variable "auto_stop_cron" {
  type    = string
  default = "0 12 * * *"
}
variable "timezone" {
  type    = string
  default = "Etc/UTC"
}

# Nightly stop schedule applied to both hosts (start is on-demand/manual).
resource "google_compute_resource_policy" "auto_stop" {
  name   = "${var.name_prefix}-auto-stop"
  region = var.region
  instance_schedule_policy {
    time_zone = var.timezone
    vm_stop_schedule {
      schedule = var.auto_stop_cron
    }
  }
}

locals {
  common_labels = {
    project     = "correlix-faultlab"
    environment = "lab"
    owner       = "rao"
    cloud       = "gcp"
    managed_by  = "terraform"
  }
  boot_image = "debian-cloud/debian-12"
}

resource "google_compute_instance" "app" {
  name         = "${var.name_prefix}-app-host-01"
  machine_type = var.machine_type
  zone         = var.zone
  labels       = merge(local.common_labels, { app_id = "store" })

  boot_disk {
    initialize_params {
      image = local.boot_image
      size  = 10
      type  = "pd-standard"
    }
  }
  network_interface {
    subnetwork = var.subnet_id
    network_ip = var.app_private_ip
    # no access_config = no external IP (cost + attack surface)
  }
  resource_policies = [google_compute_resource_policy.auto_stop.id]
  # deletion + stop safety: allow stopping to change props
  allow_stopping_for_update = true
}

resource "google_compute_instance" "data" {
  name         = "${var.name_prefix}-data-host-01"
  machine_type = var.machine_type
  zone         = var.zone
  labels       = merge(local.common_labels, { app_id = "data" })

  boot_disk {
    initialize_params {
      image = local.boot_image
      size  = 10
      type  = "pd-standard"
    }
  }
  network_interface {
    subnetwork = var.subnet_id
    network_ip = var.data_private_ip
  }
  resource_policies         = [google_compute_resource_policy.auto_stop.id]
  allow_stopping_for_update = true
}

output "app_instance" { value = google_compute_instance.app.name }
output "data_instance" { value = google_compute_instance.data.name }
