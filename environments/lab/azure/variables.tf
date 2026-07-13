variable "subscription_id" { type = string }

variable "location" {
  type    = string
  default = "westus2"
}

variable "name_prefix" {
  type    = string
  default = "correlix"
}

variable "lab_cidr" {
  type    = string
  default = "10.70.245.0/24"
}

variable "lab_client_cidrs" {
  type    = list(string)
  default = ["172.40.40.0/24"]
}

variable "lab_public_ip" { type = string }

variable "azure_vnet_cidr" {
  description = "Owner-approved D1 renumber (doc default 10.70/16 collides with real lab)"
  type        = string
  default     = "10.61.0.0/16"
}

variable "nva_private_ip" {
  type    = string
  default = "10.61.2.10"
}

variable "nva_vm_size" {
  type    = string
  default = "Standard_B2pts_v2" # ARM64: only p-series open to this subscription in westus2 (D5)
}

variable "host_vm_size" {
  type    = string
  default = "Standard_B2pls_v2" # ARM64 2 vCPU / 4 GB; regional quota = 4 vCPU total (D5)
}

variable "kv_name" {
  type    = string
  default = "correlix-kv-8d0f"
}

variable "psk" {
  type      = string
  sensitive = true
}

variable "ssh_public_key" { type = string }

variable "monthly_budget_usd" {
  type    = number
  default = 50
}

variable "budget_email" { type = string }

variable "image_sku" {
  type    = string
  default = "server-arm64" # D5: ARM-only SKUs available to this subscription
}

variable "enable_data_host" {
  description = "D5: false = combined app+data host (4-vCPU regional quota)"
  type        = bool
  default     = false
}
