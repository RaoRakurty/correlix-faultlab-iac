terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
  backend "s3" {
    # bucket/key/region supplied via backend.hcl (see README); native S3 lockfile
    use_lockfile = true
  }
}

provider "aws" {
  region = var.aws_region
  default_tags {
    tags = {
      project     = "correlix-faultlab"
      environment = "lab"
      owner       = "rao"
      cloud       = "aws"
      managed_by  = "terraform"
    }
  }
}

# --- Cost control first (HLD §14.2): monthly budget with 50/80/100% alerts ---
resource "aws_budgets_budget" "monthly" {
  name         = "correlix-faultlab-monthly"
  budget_type  = "COST"
  limit_amount = var.monthly_budget_usd
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.budget_email]
    }
  }
}

# --- Network foundation (§7.1/§7.2) ---
module "network" {
  source      = "../../../modules/aws-network"
  name_prefix = var.name_prefix
  vpc_cidr    = var.aws_vpc_cidr
  lab_cidr    = var.lab_cidr
  az_a        = "${var.aws_region}${var.az_a_suffix}"
}

# --- StrongSwan VPN/NAT NVA (§7.2/§7.3, responder; lab initiates) ---
module "vpn_nva" {
  source        = "../../../modules/aws-vpn-nva"
  name_prefix   = var.name_prefix
  vpc_id        = module.network.vpc_id
  vpc_cidr      = module.network.vpc_cidr
  lab_cidr      = var.lab_cidr
  lab_public_ip = var.lab_public_ip
  subnet_id     = module.network.public_a_subnet_id
  private_ip    = var.nva_private_ip
  instance_type = var.nva_instance_type
  rt_app_id     = module.network.rt_app_id
  rt_data_id    = module.network.rt_data_id
  psk_ssm_param = var.psk_ssm_param
  xfrm_if_id    = 60
}

output "nva_public_ip" { value = module.vpn_nva.public_ip }
output "nva_private_ip" { value = module.vpn_nva.private_ip }
output "nva_instance_id" { value = module.vpn_nva.instance_id }
output "vpc_id" { value = module.network.vpc_id }
output "app_a_subnet_id" { value = module.network.app_a_subnet_id }
output "data_a_subnet_id" { value = module.network.data_a_subnet_id }
