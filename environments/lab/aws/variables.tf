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

variable "monthly_budget_usd" {
  type    = string
  default = "20"
}

variable "budget_email" {
  type = string
}
