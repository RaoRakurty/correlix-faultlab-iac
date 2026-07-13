# Azure network foundation — HLD/LLD v1.0 §8.1/§8.2 with owner-approved D1 renumber
# (VNet 10.61.0.0/16; doc default 10.70/16 collides with the real lab).

variable "name_prefix" { type = string }
variable "rg_name" { type = string }
variable "location" { type = string }
variable "vnet_cidr" { type = string }
variable "lab_cidr" { type = string }
variable "lab_cidrs" {
  type    = list(string)
  default = []
}
variable "lab_public_ip" { type = string }
variable "nva_private_ip" { type = string }

locals {
  lab_prefixes = distinct(concat([var.lab_cidr], var.lab_cidrs))
}

resource "azurerm_virtual_network" "this" {
  name                = "${var.name_prefix}-vnet"
  resource_group_name = var.rg_name
  location            = var.location
  address_space       = [var.vnet_cidr]
}

resource "azurerm_subnet" "nva" {
  name                 = "nva"
  resource_group_name  = var.rg_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [cidrsubnet(var.vnet_cidr, 11, 16)] # 10.61.2.0/27
}

resource "azurerm_subnet" "app_a" {
  name                 = "app-a"
  resource_group_name  = var.rg_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [cidrsubnet(var.vnet_cidr, 8, 10)] # 10.61.10.0/24
}

resource "azurerm_subnet" "data_a" {
  name                 = "data-a"
  resource_group_name  = var.rg_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [cidrsubnet(var.vnet_cidr, 8, 30)] # 10.61.30.0/24
}

# --- NSGs (§8/§12.2) ---
resource "azurerm_network_security_group" "nva" {
  name                = "${var.name_prefix}-nsg-nva"
  location            = var.location
  resource_group_name = var.rg_name

  security_rule {
    name                       = "ike-from-lab"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Udp"
    source_port_range          = "*"
    destination_port_ranges    = ["500", "4500"]
    source_address_prefix      = "${var.lab_public_ip}/32"
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "icmp-underlay-witness"
    priority                   = 105
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Icmp"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "${var.lab_public_ip}/32"
    destination_address_prefix = "*"
    description                = "underlay-witness: lab egress ICMP echo (owner-approved 2026-07-13)"
  }
  security_rule {
    name                       = "east-west"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefixes    = concat([var.vnet_cidr], local.lab_prefixes)
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "fwd-lab-vnet-out"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefixes    = concat([var.vnet_cidr], local.lab_prefixes)
    destination_address_prefixes = concat([var.vnet_cidr], local.lab_prefixes)
  }
}

resource "azurerm_network_security_group" "app" {
  name                = "${var.name_prefix}-nsg-app"
  location            = var.location
  resource_group_name = var.rg_name

  security_rule {
    name                       = "lab-and-vnet"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefixes    = concat([var.vnet_cidr], local.lab_prefixes)
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "to-lab-out"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix        = "*"
    destination_address_prefixes = local.lab_prefixes
  }
}

resource "azurerm_network_security_group" "data" {
  name                = "${var.name_prefix}-nsg-data"
  location            = var.location
  resource_group_name = var.rg_name

  security_rule {
    name                       = "deps-from-app"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["5432", "6379", "5672", "15672", "9000", "9001"]
    source_address_prefix      = cidrsubnet(var.vnet_cidr, 8, 10)
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "lab-admin"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefixes    = local.lab_prefixes
    destination_address_prefix = "*"
  }
  security_rule {
    name                       = "to-lab-out"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix        = "*"
    destination_address_prefixes = local.lab_prefixes
  }
}

resource "azurerm_subnet_network_security_group_association" "nva" {
  subnet_id                 = azurerm_subnet.nva.id
  network_security_group_id = azurerm_network_security_group.nva.id
}

resource "azurerm_subnet_network_security_group_association" "app" {
  subnet_id                 = azurerm_subnet.app_a.id
  network_security_group_id = azurerm_network_security_group.app.id
}

resource "azurerm_subnet_network_security_group_association" "data" {
  subnet_id                 = azurerm_subnet.data_a.id
  network_security_group_id = azurerm_network_security_group.data.id
}

# --- UDRs (§8.2): lab via NVA; 0/0 via NVA (app SNAT + D4-parity for data) ---
resource "azurerm_route_table" "app" {
  name                = "${var.name_prefix}-rt-app"
  location            = var.location
  resource_group_name = var.rg_name

  dynamic "route" {
    for_each = local.lab_prefixes
    content {
      name                   = "lab-via-nva-${replace(route.value, "/[./]/", "-")}"
      address_prefix         = route.value
      next_hop_type          = "VirtualAppliance"
      next_hop_in_ip_address = var.nva_private_ip
    }
  }
  route {
    name                   = "default-via-nva"
    address_prefix         = "0.0.0.0/0"
    next_hop_type          = "VirtualAppliance"
    next_hop_in_ip_address = var.nva_private_ip
  }
}

resource "azurerm_route_table" "data" {
  name                = "${var.name_prefix}-rt-data"
  location            = var.location
  resource_group_name = var.rg_name

  dynamic "route" {
    for_each = local.lab_prefixes
    content {
      name                   = "lab-via-nva-${replace(route.value, "/[./]/", "-")}"
      address_prefix         = route.value
      next_hop_type          = "VirtualAppliance"
      next_hop_in_ip_address = var.nva_private_ip
    }
  }
  route {
    name                   = "default-via-nva"
    address_prefix         = "0.0.0.0/0"
    next_hop_type          = "VirtualAppliance"
    next_hop_in_ip_address = var.nva_private_ip
  }
}

resource "azurerm_subnet_route_table_association" "app" {
  subnet_id      = azurerm_subnet.app_a.id
  route_table_id = azurerm_route_table.app.id
}

resource "azurerm_subnet_route_table_association" "data" {
  subnet_id      = azurerm_subnet.data_a.id
  route_table_id = azurerm_route_table.data.id
}

output "vnet_id" { value = azurerm_virtual_network.this.id }
output "nva_subnet_id" { value = azurerm_subnet.nva.id }
output "app_subnet_id" { value = azurerm_subnet.app_a.id }
output "data_subnet_id" { value = azurerm_subnet.data_a.id }
