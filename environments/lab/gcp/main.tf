# GCP lab environment — parity with environments/lab/aws (§7/§14).
# Cost control FIRST (a billing budget with 50/80/100% alerts), then the network,
# then the app/data hosts. The strongSwan NVA + on-demand LB/NAT are separate
# opt-in modules (see modules/gcp-vpn-nva, gcp-network enable_nat) applied only
# for a fidelity window and destroyed after — nothing billed sits idle.

terraform {
  required_version = ">= 1.10"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }
  # backend "gcs" { ... }  # supply via backend.hcl (bucket/prefix), like AWS S3
}

provider "google" {
  project = var.project_id
  region  = var.region
  zone    = var.zone
}

# --- Cost control first (§14.2): monthly budget with 50/80/100% alerts ---
# Requires the Billing Budgets API + billing_account. Alerts email the owner well
# before any runaway. This is the money-leak tripwire the whole lab sits behind.
resource "google_billing_budget" "monthly" {
  billing_account = var.billing_account_id
  display_name    = "${var.name_prefix}-monthly"

  budget_filter {
    projects = ["projects/${var.project_number}"]
  }
  amount {
    specified_amount {
      currency_code = "USD"
      units         = var.monthly_budget_usd
    }
  }
  dynamic "threshold_rules" {
    for_each = [0.5, 0.8, 1.0]
    content {
      threshold_percent = threshold_rules.value
      spend_basis       = "CURRENT_SPEND"
    }
  }
  # all_updates_rule → Pub/Sub/email wiring is added when a notification channel
  # exists; the threshold alerts already surface in the console + billing emails.
}

# --- Network foundation (VPC, subnet+flow-logs, firewall, Cloud Router) ---
module "network" {
  source      = "../../../modules/gcp-network"
  name_prefix = var.name_prefix
  vpc_cidr    = var.vpc_cidr
  region      = var.region
  lab_cidrs   = var.lab_cidrs
  enable_nat  = var.enable_nat # OFF by default — flip on only for a drill window
}

# --- App/data hosts (e2-micro, auto-stop, no public IP) ---
module "compute" {
  source          = "../../../modules/gcp-compute"
  name_prefix     = var.name_prefix
  region          = var.region
  zone            = var.zone
  subnet_id       = module.network.subnet_id
  app_private_ip  = var.app_private_ip
  data_private_ip = var.data_private_ip
  machine_type    = var.machine_type
  auto_stop_cron  = var.auto_stop_cron
}

# --- StrongSwan VPN/NAT NVA (opt-in: establishes the private seam to the lab) ---
# Uncomment to build the tunnel endpoint (parity with the AWS NVA). Kept separate
# so basic inventory/metrics work without it — the private-connectivity RCA lane
# needs it, plain host telemetry does not.
# module "vpn_nva" {
#   source        = "../../../modules/gcp-vpn-nva"
#   name_prefix   = var.name_prefix
#   network_id    = module.network.network_id
#   subnet_id     = module.network.subnet_id
#   zone          = var.zone
#   nva_private_ip = var.nva_private_ip
#   lab_public_ip = var.lab_public_ip
#   lab_cidrs     = var.lab_cidrs
#   psk_secret_id = var.psk_secret_id
# }

output "network" { value = module.network.network_name }
output "app_host" { value = module.compute.app_instance }
output "data_host" { value = module.compute.data_instance }
