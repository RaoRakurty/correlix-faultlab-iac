# Azure public edge plane — Front Door STANDARD (WAF + L7) → NSG/VNet-flow-logs
# (firewall evidence) → app VM. Self-contained VNet so edge-demo is raze-safe.
#
# COST GUARD (verified 2026-07-15): Front Door STANDARD (~$35/mo base) — NOT
# App Gateway WAF_v2 (~$277/mo) and NOT Front Door Premium ($330). Standard
# supports CUSTOM WAF rules (used here); MANAGED OWASP rulesets require Premium,
# so we do NOT use them. + VNet flow logs (pennies) + a small B-series VM ≈
# ~$39/mo incl. Azure DNS. L7 entry is PLAIN HTTP :80, no cert (demo).
#
# Component → Correlix log lane (diagnostic settings → storage):
#   WAF   → FrontDoorWebApplicationFirewallLog   [cloud_waf_log]
#   FD    → FrontDoorAccessLog                    [cloud_lb_log]
#   probe → FrontDoorHealthProbeLog               [target-health evidence]
#   NSG   → VNet flow logs → storage              [cloud_flow_log]
#
# APPLY IS OWNER-GATED: azurerm needs an interactive `az login` + subscription.

variable "name_prefix" { type = string }
variable "rg_name" { type = string }
variable "location" {
  type    = string
  default = "westus2"
}
variable "vnet_cidr" {
  type    = string
  default = "10.63.0.0/16"
}
variable "vm_size" {
  type    = string
  default = "Standard_B2pts_v2" # ARM: only p-series open to the lab sub in westus2 (D5)
}
variable "image_sku" {
  type    = string
  default = "server-arm64" # Canonical ubuntu-24_04-lts ARM (matches lab D5)
}
variable "ssh_public_key" { type = string }
variable "logs_storage_account_name" {
  type        = string
  default     = "correlixedgelogs1"
  description = "Globally-unique storage account (3-24 lowercase alnum) for FD + VNet-flow logs."
}
variable "telemetry_sp_object_id" {
  type        = string
  default     = ""
  description = "Read-only telemetry SP granted Storage Blob Data Reader (empty = skip)."
}
# WAF Prevention vs Detection at baseline. Detection lets demo traffic through
# while still logging; the WAF-misfire scenario flips a custom rule to block.
variable "waf_prevention" {
  type    = bool
  default = false
}

# --- Network (own VNet + backend subnet; NSG = the firewall layer) ---
resource "azurerm_virtual_network" "this" {
  name                = "${var.name_prefix}-edge-vnet"
  resource_group_name = var.rg_name
  location            = var.location
  address_space       = [var.vnet_cidr]
}

resource "azurerm_subnet" "backend" {
  name                 = "edge-backend"
  resource_group_name  = var.rg_name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [cidrsubnet(var.vnet_cidr, 8, 10)] # 10.63.10.0/24
}

resource "azurerm_network_security_group" "backend" {
  name                = "${var.name_prefix}-edge-nsg"
  location            = var.location
  resource_group_name = var.rg_name
  # HTTP only from Front Door's backend IP range (service tag). Scenario D<p>4
  # inserts a higher-priority Deny for :80 here to break the firewall layer.
  security_rule {
    name                       = "http-from-frontdoor"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "80"
    source_address_prefix      = "AzureFrontDoor.Backend"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "backend" {
  subnet_id                 = azurerm_subnet.backend.id
  network_security_group_id = azurerm_network_security_group.backend.id
}

# --- Backend app VM (public IP = Front Door origin host) ---
resource "azurerm_public_ip" "backend" {
  name                = "${var.name_prefix}-edge-pip"
  location            = var.location
  resource_group_name = var.rg_name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_interface" "backend" {
  name                = "${var.name_prefix}-edge-nic"
  location            = var.location
  resource_group_name = var.rg_name
  ip_configuration {
    name                          = "ipcfg"
    subnet_id                     = azurerm_subnet.backend.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.backend.id
  }
}

resource "azurerm_linux_virtual_machine" "backend" {
  name                            = "${var.name_prefix}-edge-app-host-01"
  resource_group_name             = var.rg_name
  location                        = var.location
  size                            = var.vm_size
  admin_username                  = "azureuser"
  network_interface_ids           = [azurerm_network_interface.backend.id]
  disable_password_authentication = true
  custom_data                     = base64encode(file("${path.module}/../../cloud-init/edge-app.yaml"))

  admin_ssh_key {
    username   = "azureuser"
    public_key = var.ssh_public_key
  }
  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }
  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = var.image_sku
    version   = "latest"
  }
  tags = { app_id = "edge-demo", auto_stop = "true" }
}

# --- Front Door STANDARD: WAF + L7 LB ---
resource "azurerm_cdn_frontdoor_profile" "this" {
  name                = "${var.name_prefix}-edge-fd"
  resource_group_name = var.rg_name
  sku_name            = "Standard_AzureFrontDoor"
}

resource "azurerm_cdn_frontdoor_endpoint" "this" {
  name                     = "${var.name_prefix}-edge"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
}

resource "azurerm_cdn_frontdoor_origin_group" "this" {
  name                     = "${var.name_prefix}-edge-og"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
  load_balancing {
    sample_size                 = 4
    successful_samples_required = 2
  }
  health_probe {
    path                = "/health" # stays 200 while /boom serves 500 on /
    request_type        = "GET"
    protocol            = "Http"
    interval_in_seconds = 30
  }
}

resource "azurerm_cdn_frontdoor_origin" "backend" {
  name                          = "${var.name_prefix}-edge-origin"
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.this.id
  enabled                       = true
  host_name                     = azurerm_public_ip.backend.ip_address
  origin_host_header            = azurerm_public_ip.backend.ip_address
  http_port                     = 80
  https_port                    = 443
  priority                      = 1
  weight                        = 1000
  certificate_name_check_enabled = false # plain-HTTP origin (demo)
}

resource "azurerm_cdn_frontdoor_route" "this" {
  name                          = "${var.name_prefix}-edge-route"
  cdn_frontdoor_endpoint_id     = azurerm_cdn_frontdoor_endpoint.this.id
  cdn_frontdoor_origin_group_id = azurerm_cdn_frontdoor_origin_group.this.id
  cdn_frontdoor_origin_ids      = [azurerm_cdn_frontdoor_origin.backend.id]
  supported_protocols           = ["Http"]
  patterns_to_match             = ["/*"]
  forwarding_protocol           = "HttpOnly"
  link_to_default_domain        = true
  https_redirect_enabled        = false # demo runs plain HTTP
}

# --- WAF policy (Standard: CUSTOM rules only; NO managed OWASP = Premium) ---
resource "azurerm_cdn_frontdoor_firewall_policy" "this" {
  name                = "${var.name_prefix}edgewaf"
  resource_group_name = var.rg_name
  sku_name            = azurerm_cdn_frontdoor_profile.this.sku_name
  enabled             = true
  mode                = var.waf_prevention ? "Prevention" : "Detection"

  # Baseline custom rules chosen NOT to hit legitimate demo traffic; the
  # WAF-misfire scenario edits one to match the demo path and flips to block.
  custom_rule {
    name     = "ratelimit"
    enabled  = true
    priority = 10
    type     = "RateLimitRule"
    action   = "Block"
    rate_limit_duration_in_minutes = 1
    rate_limit_threshold           = 600 # ~10 rps sustained; demo runs 1-5 rps
    match_condition {
      match_variable = "RequestUri"
      operator       = "Contains"
      match_values   = ["/"]
    }
  }
  custom_rule {
    name     = "block-known-bad-ua"
    enabled  = true
    priority = 20
    type     = "MatchRule"
    action   = "Block"
    match_condition {
      match_variable     = "RequestHeader"
      selector           = "User-Agent"
      operator           = "Contains"
      transforms         = ["Lowercase"]
      match_values       = ["sqlmap", "nikto", "acunetix"]
    }
  }
}

resource "azurerm_cdn_frontdoor_security_policy" "this" {
  name                     = "${var.name_prefix}-edge-secpol"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.this.id
  security_policies {
    firewall {
      cdn_frontdoor_firewall_policy_id = azurerm_cdn_frontdoor_firewall_policy.this.id
      association {
        domain {
          cdn_frontdoor_domain_id = azurerm_cdn_frontdoor_endpoint.this.id
        }
        patterns_to_match = ["/*"]
      }
    }
  }
}

# --- Logs storage + Front Door diagnostic settings ---
resource "azurerm_storage_account" "logs" {
  name                            = var.logs_storage_account_name
  resource_group_name             = var.rg_name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  allow_nested_items_to_be_public = false
  min_tls_version                 = "TLS1_2"
}

resource "azurerm_monitor_diagnostic_setting" "frontdoor" {
  name               = "${var.name_prefix}-edge-fd-diag"
  target_resource_id = azurerm_cdn_frontdoor_profile.this.id
  storage_account_id = azurerm_storage_account.logs.id

  enabled_log { category = "FrontDoorAccessLog" }
  enabled_log { category = "FrontDoorWebApplicationFirewallLog" }
  enabled_log { category = "FrontDoorHealthProbeLog" }
}

# --- VNet flow logs → storage (mirror of modules/azure-network/flow_logs.tf) ---
data "azurerm_network_watcher" "regional" {
  name                = "NetworkWatcher_${var.location}"
  resource_group_name = "NetworkWatcherRG"
}

resource "azurerm_network_watcher_flow_log" "vnet" {
  name                 = "${var.name_prefix}-edge-vnet-flowlog"
  network_watcher_name = data.azurerm_network_watcher.regional.name
  resource_group_name  = data.azurerm_network_watcher.regional.resource_group_name
  target_resource_id   = azurerm_virtual_network.this.id
  storage_account_id   = azurerm_storage_account.logs.id
  enabled              = true
  retention_policy {
    enabled = true
    days    = 7
  }
}

resource "azurerm_role_assignment" "telemetry_blob_reader" {
  count                = var.telemetry_sp_object_id == "" ? 0 : 1
  scope                = azurerm_storage_account.logs.id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = var.telemetry_sp_object_id
}

output "frontdoor_endpoint_hostname" { value = azurerm_cdn_frontdoor_endpoint.this.host_name }
output "backend_public_ip" { value = azurerm_public_ip.backend.ip_address }
output "backend_vm_name" { value = azurerm_linux_virtual_machine.backend.name }
output "waf_policy_id" { value = azurerm_cdn_frontdoor_firewall_policy.this.id }
output "logs_storage_account" { value = azurerm_storage_account.logs.name }
