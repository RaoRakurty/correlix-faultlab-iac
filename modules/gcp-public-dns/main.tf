# GCP public Cloud DNS zone for the edge demo — an A record to the global LB IP,
# with query logging ON (the cloud_dns_log lane; mirrors the standing lab's
# gcp-network dns_queries pattern). OPT-IN / raze-safe: a durable delegated zone
# belongs in the STANDING env (see edge-demo-ttl.sh scope guard).

variable "name_prefix" { type = string }
variable "zone_name" {
  type        = string
  description = "Public DNS zone FQDN with trailing dot, e.g. edge-demo.example.com."
}
variable "record_name" {
  type    = string
  default = "app"
}
variable "lb_ip" { type = string }

resource "google_dns_managed_zone" "this" {
  name        = "${var.name_prefix}-edge"
  dns_name    = var.zone_name
  description = "correlix edge-demo (ephemeral; raze-safe)"
  visibility  = "public"
  # Query logging = the cloud_dns_log lane (parity with the standing zone).
  cloud_logging_config {
    enable_logging = true
  }
}

resource "google_dns_record_set" "app" {
  name         = "${var.record_name}.${var.zone_name}"
  managed_zone = google_dns_managed_zone.this.name
  type         = "A"
  ttl          = 60
  rrdatas      = [var.lb_ip]
}

output "zone_name" { value = google_dns_managed_zone.this.name }
output "name_servers" { value = google_dns_managed_zone.this.name_servers }
output "app_fqdn" { value = trimsuffix(google_dns_record_set.app.name, ".") }
