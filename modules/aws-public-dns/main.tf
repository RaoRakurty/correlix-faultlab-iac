# AWS public DNS (Route 53) for the edge demo — one public hosted zone + an
# alias A record to the ALB, plus optional public-zone query logging
# (cloud_dns_log lane).
#
# RAZE-SAFETY NOTE (see edge-demo-ttl.sh scope guard): a DURABLE delegated zone
# belongs in the STANDING env, not here — the reaper destroys edge-demo and each
# recreate churns the zone's NS set, breaking registrar delegation. This module
# is therefore OPT-IN (enable_public_dns=false by default in environments/
# edge-demo). Enable it only for a fully self-contained demo where you drive the
# ALB by this ephemeral zone's records rather than a registered domain.
#
# Public-zone query logging writes to CloudWatch Logs in us-east-1 ONLY. Pass a
# log-group ARN created against a us-east-1 provider alias in the env; leave
# empty to skip (the ALB access log already evidences requests).

variable "name_prefix" { type = string }
variable "zone_name" {
  type        = string
  description = "Public zone FQDN, e.g. edge-demo.example.com (delegation is owner-gated)."
}
variable "record_name" {
  type    = string
  default = "app"
}
variable "alb_dns_name" { type = string }
variable "alb_zone_id" { type = string }
variable "query_log_group_arn" {
  type        = string
  default     = ""
  description = "us-east-1 CloudWatch Logs group ARN for query logging; empty = no query logging."
}

resource "aws_route53_zone" "this" {
  name    = var.zone_name
  comment = "correlix edge-demo (ephemeral; raze-safe)"
}

resource "aws_route53_record" "app" {
  zone_id = aws_route53_zone.this.zone_id
  name    = "${var.record_name}.${var.zone_name}"
  type    = "A"
  alias {
    name                   = var.alb_dns_name
    zone_id                = var.alb_zone_id
    evaluate_target_health = true
  }
}

resource "aws_route53_query_log" "this" {
  count                    = var.query_log_group_arn == "" ? 0 : 1
  cloudwatch_log_group_arn = var.query_log_group_arn
  zone_id                  = aws_route53_zone.this.zone_id
}

output "zone_id" { value = aws_route53_zone.this.zone_id }
output "name_servers" { value = aws_route53_zone.this.name_servers }
output "app_fqdn" { value = aws_route53_record.app.fqdn }
