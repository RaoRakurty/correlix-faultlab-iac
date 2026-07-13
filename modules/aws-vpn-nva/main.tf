# StrongSwan VPN/NAT NVA — HLD/LLD v1.0 §7.2 "AWS NVA requirement" + §12 security zones.
# Responder-only: the lab is NAT'd and always initiates. PSK lives in SSM SecureString,
# fetched at boot via instance profile — never in user-data, state, or git.

variable "name_prefix" { type = string }
variable "vpc_id" { type = string }
variable "vpc_cidr" { type = string }
variable "lab_cidr" { type = string }
# Every on-prem prefix the tunnel must carry. lab_cidr = the WAN-edge/server LAN;
# the extra entries are LAN CLIENT subnets behind the campus fabric (a real user PC
# reaching the cloud app is the left end of the RCA service path).
variable "lab_cidrs" {
  type    = list(string)
  default = []
}
variable "lab_public_ip" { type = string }
variable "subnet_id" { type = string }
variable "private_ip" { type = string }
variable "instance_type" { type = string }
variable "rt_app_id" { type = string }
variable "rt_data_id" { type = string }
variable "psk_ssm_param" { type = string }
variable "xfrm_if_id" { type = number }
variable "data_internet_egress" {
  type    = bool
  default = true
}

locals {
  lab_prefixes = distinct(concat([var.lab_cidr], var.lab_cidrs))
}

data "aws_ami" "ubuntu_noble" {
  most_recent = true
  owners      = ["099720109477"]
  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
  filter {
    name   = "state"
    values = ["available"]
  }
}

resource "aws_security_group" "nva" {
  name        = "${var.name_prefix}-nva"
  description = "IPsec from lab public IP only; east-west from VPC and lab CIDR"
  vpc_id      = var.vpc_id

  ingress {
    description = "IKE from lab"
    from_port   = 500
    to_port     = 500
    protocol    = "udp"
    cidr_blocks = ["${var.lab_public_ip}/32"]
  }
  ingress {
    description = "NAT-T from lab"
    from_port   = 4500
    to_port     = 4500
    protocol    = "udp"
    cidr_blocks = ["${var.lab_public_ip}/32"]
  }
  ingress {
    description = "underlay-witness: lab egress ICMP echo (owner-approved 2026-07-13)"
    from_port   = 8
    to_port     = -1
    protocol    = "icmp"
    cidr_blocks = ["${var.lab_public_ip}/32"]
  }
  ingress {
    description = "East-west from VPC and lab/client subnets over tunnel"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = concat([var.vpc_cidr], local.lab_prefixes)
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "${var.name_prefix}-nva" }
}

# SSM management access (no public SSH — §12) + read-only access to the tunnel PSK.
resource "aws_iam_role" "nva" {
  name = "${var.name_prefix}-nva"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.nva.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

resource "aws_iam_role_policy" "psk_read" {
  name = "read-tunnel-psk"
  role = aws_iam_role.nva.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ssm:GetParameter"]
      Resource = "arn:aws:ssm:${data.aws_region.current.region}:${data.aws_caller_identity.current.account_id}:parameter${var.psk_ssm_param}"
    }]
  })
}

resource "aws_iam_instance_profile" "nva" {
  name = "${var.name_prefix}-nva"
  role = aws_iam_role.nva.name
}

resource "aws_instance" "nva" {
  ami                    = data.aws_ami.ubuntu_noble.id
  instance_type          = var.instance_type
  subnet_id              = var.subnet_id
  private_ip             = var.private_ip
  vpc_security_group_ids = [aws_security_group.nva.id]
  iam_instance_profile   = aws_iam_instance_profile.nva.name
  source_dest_check      = false # NVA forwards lab<->VPC traffic (§7.2)

  user_data = templatefile("${path.module}/../../cloud-init/vpn-nva-aws.yaml.tftpl", {
    lab_public_ip = var.lab_public_ip
    lab_cidr      = var.lab_cidr
    lab_ts        = join(",", local.lab_prefixes)
    lab_prefixes  = local.lab_prefixes
    vpc_cidr      = var.vpc_cidr
    psk_ssm_param = var.psk_ssm_param
    region        = data.aws_region.current.region
    xfrm_if_id    = var.xfrm_if_id
  })
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required" # IMDSv2 only
  }
  root_block_device {
    volume_type = "gp3"
    volume_size = 16
  }
  tags = {
    Name      = "${var.name_prefix}-vpn-nat-01"
    auto_stop = "false" # only 24/7 box in the lab (tunnel endpoint)
    ttl_hours = "0"
  }
}

resource "aws_eip" "nva" {
  domain   = "vpc"
  instance = aws_instance.nva.id
  tags     = { Name = "${var.name_prefix}-vpn-nat-01" }
}

# §7.2 rt-app/rt-data: lab prefix via NVA ENI; app tier default route via NVA for SNAT egress.
resource "aws_route" "app_to_lab" {
  for_each               = toset(local.lab_prefixes)
  route_table_id         = var.rt_app_id
  destination_cidr_block = each.value
  network_interface_id   = aws_instance.nva.primary_network_interface_id
}

resource "aws_route" "app_default_snat" {
  route_table_id         = var.rt_app_id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nva.primary_network_interface_id
}

# Deviation D4: doc gives rt-data no internet route, but SSM-only management (no SSH)
# and container pulls need egress. Toggle off to run data-isolation fault scenarios.
resource "aws_route" "data_default_snat" {
  count                  = var.data_internet_egress ? 1 : 0
  route_table_id         = var.rt_data_id
  destination_cidr_block = "0.0.0.0/0"
  network_interface_id   = aws_instance.nva.primary_network_interface_id
}

resource "aws_route" "data_to_lab" {
  for_each               = toset(local.lab_prefixes)
  route_table_id         = var.rt_data_id
  destination_cidr_block = each.value
  network_interface_id   = aws_instance.nva.primary_network_interface_id
}

output "public_ip" { value = aws_eip.nva.public_ip }
output "private_ip" { value = aws_instance.nva.private_ip }
output "instance_id" { value = aws_instance.nva.id }
