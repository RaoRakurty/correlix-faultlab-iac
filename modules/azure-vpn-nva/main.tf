# Azure StrongSwan VPN/NAT NVA — HLD/LLD v1.0 §8 + §9 (responder; lab initiates).
# PSK lives in Key Vault (access-policy model); VM fetches it at boot via IMDS
# managed-identity token + Key Vault REST — never in custom_data or state outputs.

variable "name_prefix" { type = string }
variable "rg_name" { type = string }
variable "location" { type = string }
variable "subnet_id" { type = string }
variable "private_ip" { type = string }
variable "vnet_cidr" { type = string }
variable "lab_cidr" { type = string }
variable "lab_cidrs" {
  type    = list(string)
  default = []
}
variable "lab_public_ip" { type = string }
variable "vm_size" { type = string }
variable "ssh_public_key" { type = string }
variable "kv_name" { type = string }
variable "psk" {
  type      = string
  sensitive = true
}
variable "xfrm_if_id" { type = number }
variable "image_sku" {
  type    = string
  default = "server"
}

locals {
  lab_prefixes = distinct(concat([var.lab_cidr], var.lab_cidrs))
}

data "azurerm_client_config" "current" {}

resource "azurerm_public_ip" "nva" {
  name                = "${var.name_prefix}-nva-pip"
  resource_group_name = var.rg_name
  location            = var.location
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_interface" "nva" {
  name                 = "${var.name_prefix}-nva-nic"
  location             = var.location
  resource_group_name  = var.rg_name
  ip_forwarding_enabled = true

  ip_configuration {
    name                          = "primary"
    subnet_id                     = var.subnet_id
    private_ip_address_allocation = "Static"
    private_ip_address            = var.private_ip
    public_ip_address_id          = azurerm_public_ip.nva.id
  }
}

resource "azurerm_key_vault" "this" {
  name                = var.kv_name
  location            = var.location
  resource_group_name = var.rg_name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  sku_name            = "standard"

  access_policy {
    tenant_id          = data.azurerm_client_config.current.tenant_id
    object_id          = data.azurerm_client_config.current.object_id
    secret_permissions = ["Get", "Set", "List", "Delete", "Purge"]
  }
}

resource "azurerm_key_vault_secret" "psk" {
  name         = "lab-azure-psk"
  value        = var.psk
  key_vault_id = azurerm_key_vault.this.id
}

resource "azurerm_linux_virtual_machine" "nva" {
  name                = "${var.name_prefix}-vpn-nat-01"
  resource_group_name = var.rg_name
  location            = var.location
  size                = var.vm_size
  admin_username      = "correlix"
  network_interface_ids = [azurerm_network_interface.nva.id]

  admin_ssh_key {
    username   = "correlix"
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
    disk_size_gb         = 30
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = var.image_sku
    version   = "latest"
  }

  identity {
    type = "SystemAssigned"
  }

  custom_data = base64encode(templatefile("${path.module}/../../cloud-init/vpn-nva-azure.yaml.tftpl", {
    lab_public_ip = var.lab_public_ip
    lab_cidr      = var.lab_cidr
    lab_ts        = join(",", local.lab_prefixes)
    lab_prefixes  = local.lab_prefixes
    vnet_cidr     = var.vnet_cidr
    kv_name       = var.kv_name
    xfrm_if_id    = var.xfrm_if_id
  }))

  tags = {
    auto_stop = "false"
    ttl_hours = "0"
  }
}

resource "azurerm_key_vault_access_policy" "nva_read" {
  key_vault_id       = azurerm_key_vault.this.id
  tenant_id          = data.azurerm_client_config.current.tenant_id
  object_id          = azurerm_linux_virtual_machine.nva.identity[0].principal_id
  secret_permissions = ["Get"]
}

output "public_ip" { value = azurerm_public_ip.nva.ip_address }
output "private_ip" { value = var.private_ip }
output "vm_id" { value = azurerm_linux_virtual_machine.nva.id }
output "vm_name" { value = azurerm_linux_virtual_machine.nva.name }
