# App/data hosts — HLD/LLD v1.0 §7.3 minimal profile + §12.2 security rules + §14 cost controls.
# No public IPs, no SSH: management via SSM over the app route table's NVA egress.
# Nightly EventBridge stop = cost safety net; hosts are started on demand for test windows.

variable "name_prefix" { type = string }
variable "vpc_id" { type = string }
variable "vpc_cidr" { type = string }
variable "lab_cidr" { type = string }
variable "lab_cidrs" {
  type    = list(string)
  default = []
}
variable "app_subnet_id" { type = string }
variable "data_subnet_id" { type = string }
variable "app_instance_type" { type = string }
variable "data_instance_type" { type = string }
variable "app_private_ip" { type = string }
variable "data_private_ip" { type = string }
variable "auto_stop_schedule" { type = string } # cron(), UTC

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

# --- Security groups (§12.2) ---
resource "aws_security_group" "app" {
  name        = "${var.name_prefix}-app"
  description = "Ingress/app tier: HTTP(S) + app ports from lab and VPC"
  vpc_id      = var.vpc_id

  ingress {
    description = "Lab/client subnets (users, probes, admin) and VPC east-west"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = concat(local.lab_prefixes, [var.vpc_cidr])
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "${var.name_prefix}-app" }
}

resource "aws_security_group" "data" {
  name        = "${var.name_prefix}-data"
  description = "Data tier: explicit dependency ports from app tier; admin from lab"
  vpc_id      = var.vpc_id

  # 5432 postgres, 6379 valkey, 5672/15672 rabbitmq, 9000/9001 minio (§10.1)
  dynamic "ingress" {
    for_each = [5432, 6379, 5672, 15672, 9000, 9001]
    content {
      description     = "app tier dependency port"
      from_port       = ingress.value
      to_port         = ingress.value
      protocol        = "tcp"
      security_groups = [aws_security_group.app.id]
    }
  }
  ingress {
    description = "Lab admin/monitoring over tunnel (HLD 12.2)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = local.lab_prefixes
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "${var.name_prefix}-data" }
}

# --- Shared instance role: SSM management only ---
resource "aws_iam_role" "host" {
  name = "${var.name_prefix}-host"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "host_ssm" {
  role       = aws_iam_role.host.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "host" {
  name = "${var.name_prefix}-host"
  role = aws_iam_role.host.name
}

locals {
  hosts = {
    app = {
      subnet_id  = var.app_subnet_id
      sg_id      = aws_security_group.app.id
      type       = var.app_instance_type
      private_ip = var.app_private_ip
      disk_gb    = 24
    }
    data = {
      subnet_id  = var.data_subnet_id
      sg_id      = aws_security_group.data.id
      type       = var.data_instance_type
      private_ip = var.data_private_ip
      disk_gb    = 32
    }
  }
}

resource "aws_instance" "host" {
  for_each = local.hosts

  ami                    = data.aws_ami.ubuntu_noble.id
  instance_type          = each.value.type
  subnet_id              = each.value.subnet_id
  private_ip             = each.value.private_ip
  vpc_security_group_ids = [each.value.sg_id]
  iam_instance_profile   = aws_iam_instance_profile.host.name

  user_data                   = file("${path.module}/../../cloud-init/faultlab-host.yaml")
  user_data_replace_on_change = true

  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    volume_type = "gp3"
    volume_size = each.value.disk_gb
  }
  tags = {
    Name      = "${var.name_prefix}-${each.key}-host-01"
    app_id    = "shared"
    auto_stop = "true"
    ttl_hours = "0"
  }
}

# --- Nightly stop safety net (§14.2) — EventBridge Scheduler calling ec2:StopInstances ---
resource "aws_iam_role" "scheduler" {
  name = "${var.name_prefix}-scheduler-stop"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "scheduler.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "scheduler_stop" {
  name = "stop-faultlab-hosts"
  role = aws_iam_role.scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ec2:StopInstances"]
      Resource = [for h in aws_instance.host : h.arn]
    }]
  })
}

resource "aws_scheduler_schedule" "nightly_stop" {
  name                         = "${var.name_prefix}-nightly-stop"
  schedule_expression          = var.auto_stop_schedule
  schedule_expression_timezone = "UTC"
  flexible_time_window {
    mode = "OFF"
  }
  target {
    arn      = "arn:aws:scheduler:::aws-sdk:ec2:stopInstances"
    role_arn = aws_iam_role.scheduler.arn
    input = jsonencode({
      InstanceIds = [for h in aws_instance.host : h.id]
    })
  }
}

output "app_host_private_ip" { value = aws_instance.host["app"].private_ip }
output "data_host_private_ip" { value = aws_instance.host["data"].private_ip }
output "instance_ids" { value = { for k, h in aws_instance.host : k => h.id } }
