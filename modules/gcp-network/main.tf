# GCP network foundation — parity with modules/aws-network (§7.1/§7.2).
# Custom-subnet VPC, one app+data subnet with VPC Flow Logs on, firewall zones,
# a Cloud Router for BGP seam telemetry, and Cloud NAT as an OPT-IN (billed
# hourly) module you enable only for a fidelity window and destroy after.

variable "name_prefix" { type = string }
variable "vpc_cidr" { type = string } # e.g. 10.62.0.0/16
variable "region" { type = string }
variable "lab_cidrs" {
  type    = list(string)
  default = []
}
# Cloud NAT bills per-hour + per-GB. OFF by default (§14 cost control) — flip on
# only inside a drill window to generate NAT/gateway telemetry, then flip off.
variable "enable_nat" {
  type    = bool
  default = false
}

resource "google_compute_network" "this" {
  name                    = "${var.name_prefix}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
}

resource "google_compute_subnetwork" "app" {
  name          = "${var.name_prefix}-usw1"
  network       = google_compute_network.this.id
  region        = var.region
  ip_cidr_range = cidrsubnet(var.vpc_cidr, 8, 10) # 10.62.10.0/24
  # VPC Flow Logs = the GCP analog of AWS VPC flow logs → the cloud-flow lane.
  # 5s aggregation, sampled — free at lab volume.
  log_config {
    aggregation_interval = "INTERVAL_5_SEC"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

# --- Firewall zones (parity with the AWS security groups) ---
# Firewall Rules Logging is ON for every rule (enabled live 2026-07-15,
# owner-approved): it is the GCP REJECT lane — GCP VPC flow logs carry no
# deny records, so rule logs are the only reject evidence.
resource "google_compute_firewall" "internal" {
  name      = "${var.name_prefix}-allow-internal"
  network   = google_compute_network.this.id
  direction = "INGRESS"
  allow {
    protocol = "all"
  }
  source_ranges = [var.vpc_cidr]
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# IPsec from the lab public IP only (UDP 500/4500 + ESP) — the tunnel terminates
# on the NVA. Parity with the AWS NVA security group's lab-only rule.
resource "google_compute_firewall" "ipsec_from_lab" {
  name      = "${var.name_prefix}-allow-ipsec-lab"
  network   = google_compute_network.this.id
  direction = "INGRESS"
  allow {
    protocol = "udp"
    ports    = ["500", "4500"]
  }
  allow {
    protocol = "esp"
  }
  source_ranges = length(var.lab_cidrs) > 0 ? var.lab_cidrs : ["0.0.0.0/0"]
  target_tags   = ["${var.name_prefix}-nva"]
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

resource "google_compute_firewall" "icmp" {
  name      = "${var.name_prefix}-allow-icmp"
  network   = google_compute_network.this.id
  direction = "INGRESS"
  allow {
    protocol = "icmp"
  }
  source_ranges = concat([var.vpc_cidr], var.lab_cidrs)
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# Behavior-identical to GCP's implied deny (which cannot log): an explicit
# lowest-priority deny-all WITH logging so DENIED records exist for the
# cloud_flow_log REJECT rollup. Mirrors live rule correlix-deny-all-log.
resource "google_compute_firewall" "deny_all_log" {
  name      = "${var.name_prefix}-deny-all-log"
  network   = google_compute_network.this.id
  direction = "INGRESS"
  priority  = 65534
  deny {
    protocol = "all"
  }
  source_ranges = ["0.0.0.0/0"]
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# Cloud DNS query logging (the cloud_dns_log lane). Requires dns.googleapis.com
# enabled on the project. Mirrors live policy correlix-dns-logging.
resource "google_dns_policy" "query_logging" {
  name           = "${var.name_prefix}-dns-logging"
  enable_logging = true
  networks {
    network_url = google_compute_network.this.id
  }
}

# --- Cloud Router: per-peer BGP state is the GCP hybrid-seam telemetry source
# (gcp.poll_router_seams reads getRouterStatus). Free. ---
resource "google_compute_router" "this" {
  name    = "${var.name_prefix}-router"
  network = google_compute_network.this.id
  region  = var.region
  bgp {
    asn = 65062
  }
}

# --- OPT-IN Cloud NAT (billed) — off unless enable_nat=true ---
resource "google_compute_router_nat" "this" {
  count                              = var.enable_nat ? 1 : 0
  name                               = "${var.name_prefix}-nat"
  router                             = google_compute_router.this.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
  log_config {
    enable = true
    filter = "ALL"
  }
}

output "network_id" { value = google_compute_network.this.id }
output "network_name" { value = google_compute_network.this.name }
output "subnet_id" { value = google_compute_subnetwork.app.id }
output "subnet_name" { value = google_compute_subnetwork.app.name }
output "router_name" { value = google_compute_router.this.name }
