variable "aws_region" {
  type    = string
  default = "us-west-2"
}

variable "az_a_suffix" {
  type    = string
  default = "a"
}

variable "name_prefix" {
  type    = string
  default = "correlix"
}

variable "lab_cidr" {
  description = "Correlix lab network reachable over the tunnel (design D2)"
  type        = string
  default     = "10.70.245.0/24"
}

# LAN CLIENT subnets behind the campus fabric (leaf/lan-sw). A real user PC here
# reaching the cloud app is the left end of the RCA service path.
variable "lab_client_cidrs" {
  type    = list(string)
  default = ["172.40.40.0/24"]
}

variable "lab_public_ip" {
  description = "Static public egress IP of the lab (tunnel initiator source)"
  type        = string
}

variable "aws_vpc_cidr" {
  type    = string
  default = "10.60.0.0/16"
}

variable "nva_private_ip" {
  type    = string
  default = "10.60.1.10" # §9.1
}

variable "nva_instance_type" {
  type    = string
  default = "t3.micro" # free-plan eligible; §7.3 minimum profile
}

variable "psk_ssm_param" {
  description = "SSM SecureString parameter holding the lab<->AWS tunnel PSK (created out of band)"
  type        = string
  default     = "/correlix-faultlab/ipsec/lab-aws-psk"
}

variable "app_instance_type" {
  type    = string
  default = "t3.small" # §7.3: 2 vCPU / 2 GB
}

variable "data_instance_type" {
  type    = string
  default = "t3.small" # §7.3 prefers 4 GB (t3.medium); starting small for cost, bump if memory pressure
}

variable "auto_stop_schedule" {
  description = "Nightly stop safety net for app/data hosts (UTC). 08:00 UTC = midnight Pacific."
  type        = string
  default     = "cron(0 8 * * ? *)"
}

variable "monthly_budget_usd" {
  type    = string
  default = "20"
}

variable "budget_email" {
  type = string
}
