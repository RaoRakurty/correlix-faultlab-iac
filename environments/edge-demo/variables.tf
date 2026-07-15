variable "name_prefix" {
  type    = string
  default = "correlix"
}

# --- Per-cloud enable toggles (bring up one cloud or all three) ---
variable "enable_aws" {
  type    = bool
  default = true
}
variable "enable_azure" {
  type    = bool
  default = false # apply is owner-gated (interactive az login) — off by default
}
variable "enable_gcp" {
  type    = bool
  default = true
}

# --- WAF/Armor enforcement. false = observe-only baseline (traffic flows +
# logs). The WAF-misfire scenario flips this (or a single rule) to enforce. ---
variable "waf_enforce" {
  type    = bool
  default = false
}

# --- DNS opt-in (default OFF; durable zones live in the STANDING env) ---
variable "enable_public_dns" {
  type    = bool
  default = false
}
variable "aws_zone_name" {
  type    = string
  default = "edge-demo.example.com"
}
variable "azure_zone_name" {
  type    = string
  default = "edge-demo.example.com"
}
variable "gcp_zone_name" {
  type    = string
  default = "edge-demo.example.com." # Cloud DNS requires the trailing dot
}

# --- AWS ---
variable "aws_region" {
  type    = string
  default = "us-west-2"
}
variable "aws_vpc_cidr" {
  type    = string
  default = "10.63.0.0/16" # avoids lab 10.60/61/62
}
variable "aws_instance_type" {
  type    = string
  default = "t3.micro"
}

# --- Azure (apply owner-gated) ---
variable "azure_subscription_id" {
  type    = string
  default = "" # set for apply; validate passes empty
}
variable "azure_location" {
  type    = string
  default = "westus2"
}
variable "azure_vnet_cidr" {
  type    = string
  default = "10.63.0.0/16"
}
variable "azure_vm_size" {
  type    = string
  default = "Standard_B2pts_v2" # ARM (lab D5 quota); override if x64 quota exists
}
variable "azure_image_sku" {
  type    = string
  default = "server-arm64"
}
variable "azure_logs_storage_account_name" {
  type    = string
  default = "correlixedgelogs1" # MUST be globally unique (3-24 lowercase alnum)
}
variable "ssh_public_key" {
  type        = string
  default     = ""
  description = "SSH public key for the Azure backend VM (required when enable_azure=true)."
}

# --- GCP ---
variable "gcp_project_id" {
  type    = string
  default = "project-cec6e343-72ee-46f4-9cd"
}
variable "gcp_region" {
  type    = string
  default = "us-west1"
}
variable "gcp_zone" {
  type    = string
  default = "us-west1-a"
}
variable "gcp_vpc_cidr" {
  type    = string
  default = "10.63.0.0/16"
}
variable "gcp_machine_type" {
  type    = string
  default = "e2-micro"
}
