# Azure app/data hosts — HLD §8.3 minimal profile. No public IPs, no inbound SSH
# (management via az vm run-command). Nightly auto-shutdown per §14.2.

variable "name_prefix" { type = string }
variable "rg_name" { type = string }
variable "location" { type = string }
variable "app_subnet_id" { type = string }
variable "data_subnet_id" { type = string }
variable "app_private_ip" { type = string }
variable "data_private_ip" { type = string }
variable "vm_size" { type = string }
variable "ssh_public_key" { type = string }
variable "auto_stop_time" {
  type    = string
  default = "1200" # UTC; 0800 collided with active drill windows (2026-07-12)
}
variable "image_sku" {
  type    = string
  default = "server"
}
variable "enable_data_host" {
  type    = bool
  default = true
}

locals {
  hosts = merge(
    { app = { subnet_id = var.app_subnet_id, ip = var.app_private_ip } },
    var.enable_data_host ? { data = { subnet_id = var.data_subnet_id, ip = var.data_private_ip } } : {}
  )
}

resource "azurerm_network_interface" "host" {
  for_each            = local.hosts
  name                = "${var.name_prefix}-${each.key}-nic"
  location            = var.location
  resource_group_name = var.rg_name

  ip_configuration {
    name                          = "primary"
    subnet_id                     = each.value.subnet_id
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value.ip
  }
}

resource "azurerm_linux_virtual_machine" "host" {
  for_each            = local.hosts
  name                = "${var.name_prefix}-${each.key}-host-01"
  resource_group_name = var.rg_name
  location            = var.location
  size                = var.vm_size
  admin_username      = "correlix"
  network_interface_ids = [azurerm_network_interface.host[each.key].id]

  admin_ssh_key {
    username   = "correlix"
    public_key = var.ssh_public_key
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
    disk_size_gb         = each.key == "data" ? 48 : 32
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = var.image_sku
    version   = "latest"
  }

  custom_data = base64encode(file("${path.module}/../../cloud-init/faultlab-host.yaml"))

  tags = {
    app_id    = "shared"
    auto_stop = "true"
    ttl_hours = "0"
  }
}

# §14.2 nightly stop safety net (08:00 UTC = midnight Pacific)
resource "azurerm_dev_test_global_vm_shutdown_schedule" "host" {
  for_each           = local.hosts
  virtual_machine_id = azurerm_linux_virtual_machine.host[each.key].id
  location           = var.location
  enabled            = true

  daily_recurrence_time = var.auto_stop_time
  timezone              = "UTC"

  notification_settings {
    enabled = false
  }
}

output "app_host_ip" { value = var.app_private_ip }
output "data_host_ip" { value = var.data_private_ip }
output "vm_names" { value = { for k, v in azurerm_linux_virtual_machine.host : k => v.name } }
