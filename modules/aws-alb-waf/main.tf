# AWS public edge plane — WAF → ALB (L7) → SG/flow-logs (firewall evidence) →
# app EC2. Self-contained (own VPC) so environments/edge-demo is safe to raze.
# Budget note: ALB (~$16/mo) + AWS WAF, 1 managed group (~$6/mo + tiny WCU) +
# VPC flow logs→S3 (pennies) + t3.micro backend (~$7.5/mo, stop when idle) ≈
# ~$28/mo standing incl. Route53. All L7 entry is PLAIN HTTP :80, no cert (demo).
#
# Component → Correlix log lane:
#   WAF     → WAF logs → S3 (bucket MUST be named aws-waf-logs-*)   [cloud_waf_log]
#   ALB     → access logs → S3 AWSLogs/<acct>/* (SSE-S3)            [cloud_lb_log]
#   SG/fw   → VPC flow logs → S3                                    [cloud_flow_log]
#   host    → EC2 metrics/status (Correlix cloud_metric, out of band)

variable "name_prefix" { type = string }
variable "vpc_cidr" {
  type    = string
  default = "10.63.0.0/16" # avoids AWS-lab 10.60, Azure 10.61, GCP 10.62
}
variable "instance_type" {
  type    = string
  default = "t3.micro" # smallest viable backend; stop when idle
}
# WAF managed rule group in COUNT (observe) vs BLOCK. Count keeps demo traffic
# flowing at baseline; the WAF-misfire scenario flips a rule to block on demand.
variable "waf_block" {
  type    = bool
  default = false
}

data "aws_region" "current" {}
data "aws_caller_identity" "current" {}
data "aws_availability_zones" "available" {
  state = "available"
}

# --- Network (own VPC, 2 public subnets — an ALB needs ≥2 AZs) ---
resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags                 = { Name = "${var.name_prefix}-edge-vpc" }
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-edge-igw" }
}

resource "aws_subnet" "public" {
  for_each                = { a = 0, b = 1 }
  vpc_id                  = aws_vpc.this.id
  cidr_block              = cidrsubnet(var.vpc_cidr, 8, each.value + 1) # 10.63.1.0/24, 10.63.2.0/24
  availability_zone       = data.aws_availability_zones.available.names[each.value]
  map_public_ip_on_launch = false
  tags                    = { Name = "${var.name_prefix}-edge-public-${each.key}" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = { Name = "${var.name_prefix}-edge-rt-public" }
}

resource "aws_route" "default" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  for_each       = aws_subnet.public
  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# --- Security groups (the "firewall layer" whose accept/reject rides flow logs) ---
resource "aws_security_group" "alb" {
  name        = "${var.name_prefix}-edge-alb"
  description = "ALB edge: HTTP :80 from the Internet (demo, no cert)"
  vpc_id      = aws_vpc.this.id
  ingress {
    description = "public HTTP"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "${var.name_prefix}-edge-alb" }
}

resource "aws_security_group" "backend" {
  name        = "${var.name_prefix}-edge-backend"
  description = "Backend app: :80 from the ALB only (scenario D<p>4 inserts a deny here)"
  vpc_id      = aws_vpc.this.id
  ingress {
    description     = "HTTP from ALB"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = { Name = "${var.name_prefix}-edge-backend" }
}

# --- Backend app VM (no public IP, no SSH; reached by the ALB in-VPC) ---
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

resource "aws_instance" "backend" {
  ami                         = data.aws_ami.ubuntu_noble.id
  instance_type               = var.instance_type
  subnet_id                   = aws_subnet.public["a"].id
  vpc_security_group_ids      = [aws_security_group.backend.id]
  associate_public_ip_address = false
  user_data                   = file("${path.module}/../../cloud-init/edge-app.yaml")
  user_data_replace_on_change = true
  metadata_options {
    http_tokens = "required"
  }
  root_block_device {
    volume_type = "gp3"
    volume_size = 10
  }
  tags = {
    Name      = "${var.name_prefix}-edge-app-host-01"
    app_id    = "edge-demo"
    auto_stop = "true"
  }
}

# --- Target group + ALB + :80 listener ---
resource "aws_lb_target_group" "backend" {
  name        = "${var.name_prefix}-edge-tg"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = aws_vpc.this.id
  target_type = "instance"
  health_check {
    path                = "/health" # stays green while /boom serves 500 on /
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 2
  }
  tags = { Name = "${var.name_prefix}-edge-tg" }
}

resource "aws_lb_target_group_attachment" "backend" {
  target_group_arn = aws_lb_target_group.backend.arn
  target_id        = aws_instance.backend.id
  port             = 80
}

resource "aws_lb" "this" {
  name               = "${var.name_prefix}-edge-alb"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = [for s in aws_subnet.public : s.id]

  access_logs {
    bucket  = aws_s3_bucket.alb_logs.id
    prefix  = "alb"
    enabled = true
  }
  depends_on = [aws_s3_bucket_policy.alb_logs]
  tags       = { Name = "${var.name_prefix}-edge-alb" }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.this.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.backend.arn
  }
}

# --- ALB access logs → S3 (SSE-S3; principal logdelivery.elasticloadbalancing) ---
resource "aws_s3_bucket" "alb_logs" {
  bucket        = "${var.name_prefix}-edge-alb-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = true # edge-demo is raze-safe; logs are 7-day ephemeral
}

resource "aws_s3_bucket_server_side_encryption_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256" # ALB access logs require SSE-S3 (AES256)
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  rule {
    id     = "expire-7d"
    status = "Enabled"
    filter {}
    expiration { days = 7 }
  }
}

resource "aws_s3_bucket_policy" "alb_logs" {
  bucket = aws_s3_bucket.alb_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "ALBAccessLogs"
      Effect    = "Allow"
      Principal = { Service = "logdelivery.elasticloadbalancing.amazonaws.com" }
      Action    = "s3:PutObject"
      Resource  = "${aws_s3_bucket.alb_logs.arn}/alb/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
    }]
  })
}

# --- WAF (WebACL on the ALB) + WAF logs → S3 (bucket MUST be aws-waf-logs-*) ---
resource "aws_wafv2_web_acl" "this" {
  name  = "${var.name_prefix}-edge-acl"
  scope = "REGIONAL"
  default_action {
    allow {}
  }
  # One managed group (cost note = 1 group). override_action count/none flips
  # the whole group between observe-only and enforce for the WAF scenario.
  rule {
    name     = "common"
    priority = 1
    dynamic "override_action" {
      for_each = var.waf_block ? [] : [1]
      content {
        count {}
      }
    }
    dynamic "override_action" {
      for_each = var.waf_block ? [1] : []
      content {
        none {}
      }
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "${var.name_prefix}-edge-common"
      sampled_requests_enabled   = true
    }
  }
  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "${var.name_prefix}-edge-acl"
    sampled_requests_enabled   = true
  }
}

resource "aws_wafv2_web_acl_association" "alb" {
  resource_arn = aws_lb.this.arn
  web_acl_arn  = aws_wafv2_web_acl.this.arn
}

resource "aws_s3_bucket" "waf_logs" {
  # WAF direct-to-S3 logging requires the bucket name to start with aws-waf-logs-.
  bucket        = "aws-waf-logs-${var.name_prefix}-edge-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_lifecycle_configuration" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id
  rule {
    id     = "expire-7d"
    status = "Enabled"
    filter {}
    expiration { days = 7 }
  }
}

resource "aws_s3_bucket_policy" "waf_logs" {
  bucket = aws_s3_bucket.waf_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AWSLogDeliveryWrite"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.waf_logs.arn}/AWSLogs/${data.aws_caller_identity.current.account_id}/*"
        Condition = {
          StringEquals = {
            "s3:x-amz-acl"      = "bucket-owner-full-control"
            "aws:SourceAccount" = data.aws_caller_identity.current.account_id
          }
        }
      },
      {
        Sid       = "AWSLogDeliveryAclCheck"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = ["s3:GetBucketAcl", "s3:ListBucket"]
        Resource  = aws_s3_bucket.waf_logs.arn
        Condition = {
          StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
        }
      }
    ]
  })
}

resource "aws_wafv2_web_acl_logging_configuration" "this" {
  resource_arn            = aws_wafv2_web_acl.this.arn
  log_destination_configs = [aws_s3_bucket.waf_logs.arn]
  depends_on              = [aws_s3_bucket_policy.waf_logs]
}

# --- VPC flow logs → S3 (the firewall-evidence lane; SG accept/reject volume) ---
resource "aws_s3_bucket" "flow_logs" {
  bucket        = "${var.name_prefix}-edge-flow-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_lifecycle_configuration" "flow_logs" {
  bucket = aws_s3_bucket.flow_logs.id
  rule {
    id     = "expire-7d"
    status = "Enabled"
    filter {}
    expiration { days = 7 }
  }
}

resource "aws_flow_log" "vpc" {
  vpc_id               = aws_vpc.this.id
  traffic_type         = "ALL"
  log_destination_type = "s3"
  log_destination      = "${aws_s3_bucket.flow_logs.arn}/flow"
  max_aggregation_interval = 60
}

output "alb_dns_name" { value = aws_lb.this.dns_name }
output "alb_zone_id" { value = aws_lb.this.zone_id }
output "alb_arn" { value = aws_lb.this.arn }
output "web_acl_arn" { value = aws_wafv2_web_acl.this.arn }
output "backend_instance_id" { value = aws_instance.backend.id }
output "alb_logs_bucket" { value = aws_s3_bucket.alb_logs.bucket }
output "waf_logs_bucket" { value = aws_s3_bucket.waf_logs.bucket }
output "flow_logs_bucket" { value = aws_s3_bucket.flow_logs.bucket }
