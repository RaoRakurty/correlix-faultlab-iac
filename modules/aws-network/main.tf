# AWS network foundation — HLD/LLD v1.0 §7.1/§7.2 (minimal profile).
# Subnets Public-B/App-B/Data-B/Reserved are on-demand profiles (enable_second_zone), not created here.

variable "vpc_cidr" { type = string }
variable "lab_cidr" { type = string }
variable "az_a" { type = string }
variable "name_prefix" { type = string }

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.name_prefix}-vpc" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-igw" }
}

resource "aws_subnet" "public_a" {
  vpc_id                  = aws_vpc.this.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 11, 8) # 10.60.1.0/27
  availability_zone       = var.az_a
  map_public_ip_on_launch = false
  tags                    = { Name = "${var.name_prefix}-public-a" }
}

resource "aws_subnet" "app_a" {
  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 10) # 10.60.10.0/24
  availability_zone = var.az_a
  tags              = { Name = "${var.name_prefix}-app-a" }
}

resource "aws_subnet" "data_a" {
  vpc_id            = aws_vpc.this.id
  cidr_block        = cidrsubnet(var.vpc_cidr, 8, 30) # 10.60.30.0/24
  availability_zone = var.az_a
  tags              = { Name = "${var.name_prefix}-data-a" }
}

# Route tables (§7.2). Routes pointing at the NVA ENI are added by the aws-vpn-nva module.
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-rt-public" }
}

resource "aws_route" "public_default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table" "app" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-rt-app" }
}

resource "aws_route_table" "data" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-rt-data" }
}

resource "aws_route_table_association" "public_a" {
  subnet_id      = aws_subnet.public_a.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "app_a" {
  subnet_id      = aws_subnet.app_a.id
  route_table_id = aws_route_table.app.id
}

resource "aws_route_table_association" "data_a" {
  subnet_id      = aws_subnet.data_a.id
  route_table_id = aws_route_table.data.id
}

# Free S3 gateway endpoint (§7.2, cost rule §14.2) — private S3/apt-via-S3 access without NAT.
data "aws_region" "current" {}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.this.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = [aws_route_table.app.id, aws_route_table.data.id]
  tags              = { Name = "${var.name_prefix}-s3-gw" }
}

output "vpc_id" { value = aws_vpc.this.id }
output "vpc_cidr" { value = aws_vpc.this.cidr_block }
output "public_a_subnet_id" { value = aws_subnet.public_a.id }
output "app_a_subnet_id" { value = aws_subnet.app_a.id }
output "data_a_subnet_id" { value = aws_subnet.data_a.id }
output "rt_app_id" { value = aws_route_table.app.id }
output "rt_data_id" { value = aws_route_table.data.id }
