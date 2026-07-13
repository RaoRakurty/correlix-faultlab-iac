terraform {
  required_version = ">= 1.10"
  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
  backend "azurerm" {
    # values in backend.hcl
  }
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = true
    }
  }
  subscription_id = var.subscription_id
}

resource "azurerm_resource_group" "lab" {
  name     = "${var.name_prefix}-faultlab"
  location = var.location
  tags = {
    project     = "correlix-faultlab"
    environment = "lab"
    owner       = "rao"
    cloud       = "azure"
    managed_by  = "terraform"
  }
}

# --- Cost control first (§14.2): subscription budget with 50/80/100% alerts ---
resource "azurerm_consumption_budget_subscription" "monthly" {
  name            = "correlix-faultlab-monthly"
  subscription_id = "/subscriptions/${var.subscription_id}"
  amount          = var.monthly_budget_usd
  time_grain      = "Monthly"

  time_period {
    start_date = "2026-07-01T00:00:00Z"
  }

  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      enabled        = true
      threshold      = notification.value
      operator       = "GreaterThan"
      threshold_type = "Actual"
      contact_emails = [var.budget_email]
    }
  }
}

module "network" {
  source         = "../../../modules/azure-network"
  name_prefix    = var.name_prefix
  rg_name        = azurerm_resource_group.lab.name
  location       = var.location
  vnet_cidr      = var.azure_vnet_cidr
  lab_cidr       = var.lab_cidr
  lab_cidrs      = var.lab_client_cidrs
  lab_public_ip  = var.lab_public_ip
  nva_private_ip = var.nva_private_ip
}

module "vpn_nva" {
  source         = "../../../modules/azure-vpn-nva"
  name_prefix    = var.name_prefix
  rg_name        = azurerm_resource_group.lab.name
  location       = var.location
  subnet_id      = module.network.nva_subnet_id
  private_ip     = var.nva_private_ip
  vnet_cidr      = var.azure_vnet_cidr
  lab_cidr       = var.lab_cidr
  lab_cidrs      = var.lab_client_cidrs
  lab_public_ip  = var.lab_public_ip
  vm_size        = var.nva_vm_size
  image_sku      = var.image_sku
  ssh_public_key = var.ssh_public_key
  kv_name        = var.kv_name
  psk            = var.psk
  xfrm_if_id     = 61
}

module "compute" {
  source          = "../../../modules/azure-compute"
  name_prefix     = var.name_prefix
  rg_name         = azurerm_resource_group.lab.name
  location        = var.location
  app_subnet_id   = module.network.app_subnet_id
  data_subnet_id  = module.network.data_subnet_id
  app_private_ip  = "10.61.10.10"
  data_private_ip = "10.61.30.10"
  vm_size         = var.host_vm_size
  image_sku       = var.image_sku
  ssh_public_key  = var.ssh_public_key
  enable_data_host = var.enable_data_host
}

output "nva_public_ip" { value = module.vpn_nva.public_ip }
output "nva_private_ip" { value = module.vpn_nva.private_ip }
output "app_host_ip" { value = module.compute.app_host_ip }
output "data_host_ip" { value = module.compute.data_host_ip }
output "rg_name" { value = azurerm_resource_group.lab.name }
output "vm_names" { value = module.compute.vm_names }
output "nva_vm_name" { value = module.vpn_nva.vm_name }
