# GCP public edge plane — Cloud Armor (WAF) + global external Application LB (L7)
# → VPC firewall (rules logging = firewall evidence) → app VM. Self-contained
# VPC so edge-demo is raze-safe.
#
# COST GUARD (verified 2026-07-15): global external Application LB (~$18/mo
# forwarding rule) + Cloud Armor STANDARD — preconfigured OWASP CRS rules ARE
# included at no surcharge. NEVER create a HIERARCHICAL Armor policy (org-level):
# it auto-enrolls Armor Enterprise (~$200/mo). This is a plain project-level
# google_compute_security_policy (default type CLOUD_ARMOR). + firewall-rules
# logging (free) + e2-micro backend ≈ ~$28.8/mo incl. Cloud DNS. Entry = HTTP :80.
#
# Component → Correlix log lane:
#   Armor    → blocks ride the LB request log        [cloud_waf_log]
#   LB       → backend-service logConfig requests     [cloud_lb_log]
#   firewall → firewall-rules logging (accept/deny)   [cloud_flow_log]

variable "name_prefix" { type = string }
variable "region" {
  type    = string
  default = "us-west1"
}
variable "zone" {
  type    = string
  default = "us-west1-a"
}
variable "vpc_cidr" {
  type    = string
  default = "10.63.0.0/16"
}
variable "machine_type" {
  type    = string
  default = "e2-micro" # free-tier eligible in us-west1
}

resource "google_compute_network" "this" {
  name                    = "${var.name_prefix}-edge-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"
}

resource "google_compute_subnetwork" "backend" {
  name          = "${var.name_prefix}-edge-usw1"
  network       = google_compute_network.this.id
  region        = var.region
  ip_cidr_range = cidrsubnet(var.vpc_cidr, 8, 10) # 10.63.10.0/24
  log_config {
    aggregation_interval = "INTERVAL_5_SEC"
    flow_sampling        = 0.5
    metadata             = "INCLUDE_ALL_METADATA"
  }
}

# --- Firewall (the evidence layer). Rules logging ON = the reject/accept lane. ---
# Google front-end + health-check ranges → backend :80.
resource "google_compute_firewall" "lb_health" {
  name      = "${var.name_prefix}-edge-allow-lb"
  network   = google_compute_network.this.id
  direction = "INGRESS"
  allow {
    protocol = "tcp"
    ports    = ["80"]
  }
  source_ranges = ["130.211.0.0/22", "35.191.0.0/16"] # GFE + health-check ranges
  target_tags   = ["${var.name_prefix}-edge-backend"]
  log_config {
    metadata = "INCLUDE_ALL_METADATA"
  }
}

# Explicit logged deny-all (parity with gcp-network deny_all_log): GCP flow logs
# carry no deny records, so rule logs are the only reject evidence for D<p>4.
resource "google_compute_firewall" "deny_all_log" {
  name      = "${var.name_prefix}-edge-deny-all-log"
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

# --- Backend app VM (no external IP; reached by the LB via GFEs) ---
resource "google_compute_instance" "backend" {
  name         = "${var.name_prefix}-edge-app-host-01"
  machine_type = var.machine_type
  zone         = var.zone
  tags         = ["${var.name_prefix}-edge-backend"]
  labels = {
    project     = "correlix-faultlab"
    environment = "edge-demo"
    owner       = "rao"
    cloud       = "gcp"
    managed_by  = "terraform"
    app_id      = "edge-demo"
  }
  boot_disk {
    initialize_params {
      image = "debian-cloud/debian-12"
      size  = 10
      type  = "pd-standard"
    }
  }
  network_interface {
    subnetwork = google_compute_subnetwork.backend.id
    network_ip = cidrhost(google_compute_subnetwork.backend.ip_cidr_range, 10) # 10.63.10.10
  }
  metadata_startup_script   = file("${path.module}/../../cloud-init/edge-app-startup.sh")
  allow_stopping_for_update = true
}

resource "google_compute_instance_group" "backend" {
  name = "${var.name_prefix}-edge-ig"
  zone = var.zone
  instances = [google_compute_instance.backend.self_link]
  named_port {
    name = "http"
    port = 80
  }
}

resource "google_compute_health_check" "backend" {
  name = "${var.name_prefix}-edge-hc"
  http_health_check {
    port         = 80
    request_path = "/health" # stays 200 while /boom serves 500 on /
  }
}

# --- Cloud Armor (STANDARD; preconfigured OWASP CRS = included, no surcharge) ---
resource "google_compute_security_policy" "this" {
  name = "${var.name_prefix}-edge-armor"
  # No `type` set → project-level CLOUD_ARMOR (Standard). NEVER set a hierarchical
  # policy here: it enrolls Armor Enterprise (~$200/mo). Rules below only match
  # attack signatures, so baseline demo traffic passes; the WAF-misfire scenario
  # adds a rule that matches the demo path to block on demand.
  rule {
    action   = "deny(403)"
    priority = 1000
    match {
      expr {
        expression = "evaluatePreconfiguredExpr('sqli-v33-stable')"
      }
    }
    description = "OWASP CRS: SQLi"
  }
  rule {
    action   = "deny(403)"
    priority = 1001
    match {
      expr {
        expression = "evaluatePreconfiguredExpr('xss-v33-stable')"
      }
    }
    description = "OWASP CRS: XSS"
  }
  rule {
    action   = "allow"
    priority = 2147483647
    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
    description = "default allow"
  }
}

# --- Global external Application LB (backend-service request logging ON) ---
resource "google_compute_backend_service" "this" {
  name                  = "${var.name_prefix}-edge-bes"
  protocol              = "HTTP"
  port_name             = "http"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  timeout_sec           = 10
  health_checks         = [google_compute_health_check.backend.id]
  security_policy       = google_compute_security_policy.this.id
  # LB request logging = the cloud_lb_log lane; Armor blocks ride these records.
  log_config {
    enable      = true
    sample_rate = 1.0
  }
  backend {
    group           = google_compute_instance_group.backend.self_link
    balancing_mode  = "UTILIZATION"
    capacity_scaler = 1.0
  }
}

resource "google_compute_url_map" "this" {
  name            = "${var.name_prefix}-edge-urlmap"
  default_service = google_compute_backend_service.this.id
}

resource "google_compute_target_http_proxy" "this" {
  name    = "${var.name_prefix}-edge-proxy"
  url_map = google_compute_url_map.this.id
}

resource "google_compute_global_address" "this" {
  name = "${var.name_prefix}-edge-ip"
}

resource "google_compute_global_forwarding_rule" "this" {
  name                  = "${var.name_prefix}-edge-fr"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  port_range            = "80"
  target                = google_compute_target_http_proxy.this.id
  ip_address            = google_compute_global_address.this.id
}

output "lb_ip" { value = google_compute_global_address.this.address }
output "backend_instance_name" { value = google_compute_instance.backend.name }
output "security_policy_name" { value = google_compute_security_policy.this.name }
output "network_name" { value = google_compute_network.this.name }
