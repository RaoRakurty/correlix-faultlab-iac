# GCP strongSwan VPN/NAT NVA — parity with modules/aws-vpn-nva (§7.2).
# An NVA VM (not managed Cloud VPN — that bills per-tunnel-hour) terminates the
# IPsec tunnel the lab initiates, and forwards east-west to the app/data subnet.
# PSK comes from Secret Manager at boot — never in user-data, state, or git.

variable "name_prefix" { type = string }
variable "network_id" { type = string }
variable "subnet_id" { type = string }
variable "zone" { type = string }
variable "nva_private_ip" { type = string } # 10.62.10.5
variable "lab_public_ip" { type = string }
variable "lab_cidrs" {
  type    = list(string)
  default = []
}
variable "psk_secret_id" { type = string }
variable "machine_type" {
  type    = string
  default = "e2-small" # a touch more than app hosts: it does crypto + forwarding
}

# Static external IP = the tunnel outer endpoint the lab dials. Free while
# attached to a running VM; a reserved-but-unused address bills a few cents/day.
resource "google_compute_address" "nva" {
  name   = "${var.name_prefix}-nva-eip"
  region = replace(var.zone, "/-[a-z]$/", "")
}

resource "google_compute_instance" "nva" {
  name           = "${var.name_prefix}-vpn-nat-01"
  machine_type   = var.machine_type
  zone           = var.zone
  can_ip_forward = true # MANDATORY for an NVA — it forwards, not just terminates
  tags           = ["${var.name_prefix}-nva"]
  labels = {
    project     = "correlix-faultlab"
    environment = "lab"
    owner       = "rao"
    cloud       = "gcp"
    managed_by  = "terraform"
    role        = "nva"
  }

  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
      type  = "pd-standard"
    }
  }

  network_interface {
    subnetwork = var.subnet_id
    network_ip = var.nva_private_ip
    access_config {
      nat_ip = google_compute_address.nva.address
    }
  }

  # strongSwan install + config; PSK fetched from Secret Manager via the VM's
  # service account (roles/secretmanager.secretAccessor) — never rendered here.
  metadata = {
    lab-public-ip = var.lab_public_ip
    lab-cidrs     = join(",", var.lab_cidrs)
    psk-secret-id = var.psk_secret_id
  }
  metadata_startup_script = file("${path.module}/startup-strongswan.sh")

  service_account {
    scopes = ["https://www.googleapis.com/auth/cloud-platform"]
  }
  allow_stopping_for_update = true
}

# Return route: traffic to the lab CIDRs egresses via the NVA (next-hop-instance).
# Parity with the AWS route-table entries pointing at the NVA ENI.
resource "google_compute_route" "to_lab" {
  for_each          = toset(var.lab_cidrs)
  name              = "${var.name_prefix}-to-lab-${index(var.lab_cidrs, each.value)}"
  network           = var.network_id
  dest_range        = each.value
  next_hop_instance = google_compute_instance.nva.id
  priority          = 100
}

output "nva_external_ip" { value = google_compute_address.nva.address }
output "nva_instance" { value = google_compute_instance.nva.name }
