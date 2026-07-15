# Entry points to drive traffic at, and the log destinations to point Correlix
# pollers / console captures at. one(...) yields the value or null when a cloud
# is disabled. (The reaper does not read these — it drives init/apply/destroy
# and checks terraform.tfstate — they are for the demo operator.)

# --- AWS ---
output "aws_alb_dns_name" { value = one(module.aws[*].alb_dns_name) }
output "aws_web_acl_arn" { value = one(module.aws[*].web_acl_arn) }
output "aws_alb_logs_bucket" { value = one(module.aws[*].alb_logs_bucket) }
output "aws_waf_logs_bucket" { value = one(module.aws[*].waf_logs_bucket) }
output "aws_flow_logs_bucket" { value = one(module.aws[*].flow_logs_bucket) }
output "aws_app_fqdn" { value = one(module.aws_dns[*].app_fqdn) }
output "aws_dns_name_servers" { value = one(module.aws_dns[*].name_servers) }

# --- Azure ---
output "azure_frontdoor_hostname" { value = one(module.azure[*].frontdoor_endpoint_hostname) }
output "azure_backend_public_ip" { value = one(module.azure[*].backend_public_ip) }
output "azure_logs_storage_account" { value = one(module.azure[*].logs_storage_account) }
output "azure_app_fqdn" { value = one(module.azure_dns[*].app_fqdn) }
output "azure_dns_name_servers" { value = one(module.azure_dns[*].name_servers) }

# --- GCP ---
output "gcp_lb_ip" { value = one(module.gcp[*].lb_ip) }
output "gcp_security_policy" { value = one(module.gcp[*].security_policy_name) }
output "gcp_app_fqdn" { value = one(module.gcp_dns[*].app_fqdn) }
output "gcp_dns_name_servers" { value = one(module.gcp_dns[*].name_servers) }
