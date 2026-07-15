# GCP lab variables — parity with environments/lab/aws/variables.tf.
# Defaults match what was hand-built on 2026-07-15 (correlix-vpc / correlix-usw1
# / 10.62.x) so `terraform import` can adopt the live resources cleanly.

variable "project_id" {
  type    = string
  default = "project-cec6e343-72ee-46f4-9cd"
}

# Numeric project number (for the budget filter) — from `gcloud projects describe`.
variable "project_number" {
  type = string
}

variable "billing_account_id" {
  type        = string
  description = "Billing account id, e.g. 0X0X0X-0X0X0X-0X0X0X (from Billing → Account management)."
}

variable "budget_email" {
  type    = string
  default = "correlixlens@gmail.com"
}

variable "monthly_budget_usd" {
  type    = string
  default = "20"
}

variable "region" {
  type    = string
  default = "us-west1"
}

variable "zone" {
  type    = string
  default = "us-west1-a"
}

variable "name_prefix" {
  type    = string
  default = "correlix"
}

variable "vpc_cidr" {
  type    = string
  default = "10.62.0.0/16" # avoids AWS 10.60/16 and Azure 10.61/16
}

variable "machine_type" {
  type    = string
  default = "e2-micro" # free-tier eligible in us-west1/central1/east1
}

variable "app_private_ip" {
  type    = string
  default = "10.62.10.10"
}

variable "data_private_ip" {
  type    = string
  default = "10.62.10.30"
}

variable "nva_private_ip" {
  type    = string
  default = "10.62.10.5"
}

variable "auto_stop_cron" {
  type    = string
  default = "0 12 * * *" # nightly 12:00 UTC stop — cost net (parity with AWS)
}

# On-demand Cloud NAT (billed hourly) — OFF unless a drill window needs it.
variable "enable_nat" {
  type    = bool
  default = false
}

# --- NVA / tunnel inputs (only needed when the vpn_nva module is enabled) ---
variable "lab_public_ip" {
  type    = string
  default = "207.47.61.83" # lab WAN-edge egress (same as the ICMP-witness allow)
}

variable "lab_cidrs" {
  type    = list(string)
  default = ["10.70.245.0/24"] # lab server LAN; add client subnets as needed
}

variable "psk_secret_id" {
  type        = string
  default     = ""
  description = "Secret Manager secret id holding the IPsec PSK (never in git/state)."
}
