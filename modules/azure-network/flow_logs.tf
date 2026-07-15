# VNet flow logs → storage account (the cloud_flow_log / cloud_flow_volume
# lanes; NSG flow logs retire 2027-09 — VNet flow logs only).
# Mirrors live enablement 2026-07-15 (owner, via Cloud Shell): storage account
# correlixlablogs1 (LRS, no public blob access) + flow log correlix-vnet-flowlog
# (7d retention) + Storage Blob Data Reader for the read-only telemetry SP.
# Poller gate: AZURE_LOGS_STORAGE_ACCOUNT=<account name>.

variable "telemetry_sp_object_id" {
  description = "Object id of the read-only telemetry service principal granted blob read on the logs account (empty = skip the grant)"
  type        = string
  default     = ""
}

resource "azurerm_storage_account" "logs" {
  # Live name is correlixlablogs1; storage names are global — keep it stable.
  name                            = replace("${var.name_prefix}lablogs1", "-", "")
  resource_group_name             = var.rg_name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  account_kind                    = "StorageV2"
  allow_nested_items_to_be_public = false
  min_tls_version                 = "TLS1_2"
}

data "azurerm_network_watcher" "regional" {
  name                = "NetworkWatcher_${var.location}"
  resource_group_name = "NetworkWatcherRG"
}

resource "azurerm_network_watcher_flow_log" "vnet" {
  name                 = "${var.name_prefix}-vnet-flowlog"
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

output "logs_storage_account" { value = azurerm_storage_account.logs.name }
