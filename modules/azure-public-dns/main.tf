# Azure public DNS zone for the edge demo — a CNAME to the Front Door endpoint,
# plus optional query logging via diagnostic settings (cloud_dns_log lane).
# OPT-IN / raze-safe (see aws-public-dns raze-safety note + edge-demo-ttl.sh):
# a durable delegated zone belongs in the STANDING env, not here.

variable "name_prefix" { type = string }
variable "rg_name" { type = string }
variable "zone_name" {
  type        = string
  description = "Public DNS zone FQDN (delegation is owner-gated)."
}
variable "record_name" {
  type    = string
  default = "app"
}
variable "frontdoor_endpoint_hostname" { type = string }
variable "query_log_storage_account_id" {
  type        = string
  default     = ""
  description = "Storage account id for DNS query-log diagnostic settings; empty = skip."
}

resource "azurerm_dns_zone" "this" {
  name                = var.zone_name
  resource_group_name = var.rg_name
}

resource "azurerm_dns_cname_record" "app" {
  name                = var.record_name
  zone_name           = azurerm_dns_zone.this.name
  resource_group_name = var.rg_name
  ttl                 = 60
  record              = var.frontdoor_endpoint_hostname
}

resource "azurerm_monitor_diagnostic_setting" "dns" {
  count              = var.query_log_storage_account_id == "" ? 0 : 1
  name               = "${var.name_prefix}-edge-dns-diag"
  target_resource_id = azurerm_dns_zone.this.id
  storage_account_id = var.query_log_storage_account_id
  enabled_log { category = "QueryAnswerLog" }
}

output "zone_name" { value = azurerm_dns_zone.this.name }
output "name_servers" { value = azurerm_dns_zone.this.name_servers }
output "app_fqdn" { value = "${azurerm_dns_cname_record.app.name}.${azurerm_dns_zone.this.name}" }
