# =============================================================================
# environments/edge-demo — TRI-CLOUD PUBLIC EDGE PLANE for the Correlix demo
# (end user → DNS → WAF → L7 LB → firewall-evidence → app VM), on AWS/Azure/GCP,
# every component log-enabled so it renders in Correlix.
#
# ---- BUDGET FIRST (verified 2026-07-15) --------------------------------------
#   AWS    ALB + WAF (1 managed group) + VPC flow logs→S3 + Route53  ≈ $28.0/mo
#   Azure  Front Door STANDARD + VNet flow logs + Azure DNS          ≈ $39.0/mo
#   GCP    global ext ALB + Cloud Armor STANDARD + fw-logs + Cloud DNS≈ $28.8/mo
#   ------------------------------------------------------------------  --------
#   All three standing                                               ≈ $95.8/mo
#                                                                   ≈ $0.13/hr
#
# Existence-billed → the OFF switch is `terraform destroy`. Guarded by
# scripts/edge-demo-ttl.sh: $10 hard budget, conservative $0.16/hr rate →
# ~60h of runtime; a cron `reap` destroys THIS env on lease-expiry/budget.
# LOCAL state on purpose (no backend block) so the reaper's has_state() check on
# terraform.tfstate works and the env is always safe to raze.
#
# Per-cloud toggles (enable_aws/enable_azure/enable_gcp) let a demo bring up one
# cloud or all three. DNS is OPT-IN and default-OFF (raze-safety: durable
# delegated zones live in the STANDING env — see edge-demo-ttl.sh scope guard).
# =============================================================================

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }
  # No backend block → LOCAL state (see header). The reaper drives this dir.
}

# --- AWS: ambient ~/.aws creds (same as environments/lab/aws) ---
provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      project     = "correlix-faultlab"
      environment = "edge-demo"
      owner       = "rao"
      cloud       = "aws"
      managed_by  = "terraform"
    }
  }
}

# --- Azure: subscription_id + interactive `az login` (APPLY IS OWNER-GATED) ---
provider "azurerm" {
  features {}
  subscription_id = var.azure_subscription_id
}

# --- GCP: ADC (authorized-user) at /home/rao/.config/gcp/correlix-gcp.json;
# export GOOGLE_APPLICATION_CREDENTIALS to that path (see README). ---
provider "google" {
  project = var.gcp_project_id
  region  = var.gcp_region
  zone    = var.gcp_zone
}

# =====================  AWS edge  ============================================
module "aws" {
  source        = "../../modules/aws-alb-waf"
  count         = var.enable_aws ? 1 : 0
  name_prefix   = var.name_prefix
  vpc_cidr      = var.aws_vpc_cidr
  instance_type = var.aws_instance_type
  waf_block     = var.waf_enforce
}

module "aws_dns" {
  source       = "../../modules/aws-public-dns"
  count        = var.enable_aws && var.enable_public_dns ? 1 : 0
  name_prefix  = var.name_prefix
  zone_name    = var.aws_zone_name
  alb_dns_name = module.aws[0].alb_dns_name
  alb_zone_id  = module.aws[0].alb_zone_id
  # query_log_group_arn left empty: public-zone query logging needs a us-east-1
  # CloudWatch group (add a us-east-1 provider alias + group when required).
}

# =====================  Azure edge  =========================================
resource "azurerm_resource_group" "edge" {
  count    = var.enable_azure ? 1 : 0
  name     = "${var.name_prefix}-edge-demo"
  location = var.azure_location
  tags = {
    project     = "correlix-faultlab"
    environment = "edge-demo"
    owner       = "rao"
    cloud       = "azure"
    managed_by  = "terraform"
  }
}

module "azure" {
  source                    = "../../modules/azure-frontdoor-waf"
  count                     = var.enable_azure ? 1 : 0
  name_prefix               = var.name_prefix
  rg_name                   = azurerm_resource_group.edge[0].name
  location                  = var.azure_location
  vnet_cidr                 = var.azure_vnet_cidr
  vm_size                   = var.azure_vm_size
  image_sku                 = var.azure_image_sku
  ssh_public_key            = var.ssh_public_key
  logs_storage_account_name = var.azure_logs_storage_account_name
  waf_prevention            = var.waf_enforce
}

module "azure_dns" {
  source                      = "../../modules/azure-public-dns"
  count                       = var.enable_azure && var.enable_public_dns ? 1 : 0
  name_prefix                 = var.name_prefix
  rg_name                     = azurerm_resource_group.edge[0].name
  zone_name                   = var.azure_zone_name
  frontdoor_endpoint_hostname = module.azure[0].frontdoor_endpoint_hostname
}

# =====================  GCP edge  ===========================================
module "gcp" {
  source       = "../../modules/gcp-lb-armor"
  count        = var.enable_gcp ? 1 : 0
  name_prefix  = var.name_prefix
  region       = var.gcp_region
  zone         = var.gcp_zone
  vpc_cidr     = var.gcp_vpc_cidr
  machine_type = var.gcp_machine_type
}

module "gcp_dns" {
  source      = "../../modules/gcp-public-dns"
  count       = var.enable_gcp && var.enable_public_dns ? 1 : 0
  name_prefix = var.name_prefix
  zone_name   = var.gcp_zone_name
  lb_ip       = module.gcp[0].lb_ip
}
