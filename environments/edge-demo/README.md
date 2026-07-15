# edge-demo — tri-cloud public edge plane

Apply-ready Terraform for the demo where **end-user traffic flows
end-to-end through DNS → WAF → L7 load balancer → firewall-evidence → app VM**
on AWS, Azure and GCP, with **every component's logs enabled** so they render
in Correlix. This is the *public* plane (Plane A) that complements the standing
private/hybrid plane in `environments/lab`.

See the design: `NetOps_Observability/docs/design/cloud-demo-traffic-program.md`.

## Cost (verified 2026-07-15) — budget first

| Cloud | Chain | ~$/mo |
|---|---|---|
| AWS   | ALB + WAF (1 managed group) + VPC flow logs→S3 + Route53 | 28.0 |
| Azure | Front Door **Standard** + VNet flow logs + Azure DNS | 39.0 |
| GCP   | global ext ALB + Cloud Armor **Standard** + fw-logs + Cloud DNS | 28.8 |
| **All three** | | **95.8** (~$0.13/hr) |

Deliberately avoided: Azure App Gateway WAF_v2 (~$277/mo) and Front Door
Premium ($330); GCP hierarchical Armor policy (enrolls Armor Enterprise
~$200/mo); appliance firewalls (~$288/mo each) — the firewall layer is
flow-logs / firewall-rules-logging. All L7 entry points serve **plain HTTP :80,
no cert** (demo only).

## The $10 lease guard

The estate is existence-billed, so the off switch is `terraform destroy`. It is
driven by **`scripts/edge-demo-ttl.sh`** (already built): a $10 hard budget, a
conservative $0.16/hr rate → ~60h of runtime, and a cron `reap` that destroys
**this env** on lease-expiry or budget-trip. This env uses **local state** (no
backend block) so the reaper's `has_state()` check works and the env is always
safe to raze.

```
edge-demo-ttl.sh up [hours]   # plan + confirm + apply, start the lease
edge-demo-ttl.sh status       # lease + spend ledger
edge-demo-ttl.sh extend <h>   # demo running long
edge-demo-ttl.sh down         # destroy now
edge-demo-ttl.sh reap         # cron: destroy on expiry/budget
```

## Demo flow: up → drive traffic → fault → capture → destroy

1. **Up** — `cp terraform.tfvars.example terraform.tfvars`, edit toggles, then
   `scripts/edge-demo-ttl.sh up 4`. AWS + GCP build on ambient creds; Azure is
   owner-gated (below).
2. **Drive traffic** at the entry points from `terraform output`:
   - AWS `aws_alb_dns_name`, Azure `azure_frontdoor_hostname`, GCP `gcp_lb_ip`.
   - Point tgen / a lab client behind the leaf at `http://<entry>/` (1–5 rps).
     `/` = 200, `/health` = 200, `/boom` arms a persistent 500 on `/`,
     `/heal` clears it.
3. **Baseline capture** — confirm every component log flows (pre-fault shots).
4. **Faults** (per `cloud-demo-traffic-program.md` §3, order 3→2→4→1→5→6):
   - **LB target kill** `curl http://<entry>/boom` (health stays green → LB-vs-target split); revert `/heal`.
   - **WAF misfire** set `waf_enforce = true` (or edit one rule to match the demo path) → WAF BLOCK spike; revert.
   - **Firewall block** insert a deny on the backend SG/NSG/GCP rule for :80 → flow-log REJECT rollup.
   - **DNS breakage** blackhole the app record (needs `enable_public_dns`).
   - **Host stop** stop the backend VM → honest power_state degrade.
   - **Tunnel/underlay** reuse the existing WU drill in `environments/lab`.
5. **Destroy** — `edge-demo-ttl.sh down` (or let `reap` do it).

## Component → Correlix log-lane wiring

| Component | AWS | Azure | GCP | Correlix kind |
|---|---|---|---|---|
| DNS | Route53 zone (+query log, opt-in) | DNS zone (+diag) | Cloud DNS (query logging ON) | `cloud_dns_log` |
| WAF | WAF logs → S3 `aws-waf-logs-*` | `FrontDoorWebApplicationFirewallLog` → storage | Armor blocks in LB request log | `cloud_waf_log` |
| LB | ALB access logs → S3 `AWSLogs/<acct>/*` | `FrontDoorAccessLog` → storage | backend-service `logConfig` (sample 1.0) | `cloud_lb_log` |
| Firewall | VPC flow logs → S3 | VNet flow logs → storage | firewall-rules logging (+logged deny-all) | `cloud_flow_log` |
| Host | EC2 metrics/status | Azure Monitor | Cloud Monitoring | `cloud_metric`/status |

## Provider auth

- **AWS** — ambient `~/.aws` (same as `environments/lab/aws`).
- **GCP** — ADC: `export GOOGLE_APPLICATION_CREDENTIALS=/home/rao/.config/gcp/correlix-gcp.json`
  (authorized-user ADC; the loader handles the `authorized_user` type).
- **Azure — APPLY IS OWNER-GATED.** Needs interactive `az login` + a
  `azure_subscription_id`, an `ssh_public_key`, and a globally-unique
  `azure_logs_storage_account_name`. Keep `enable_azure = false` until then.
  `terraform validate` passes with these empty.

## Gate

`terraform init -backend=false && terraform validate` must pass here and covers
all six new modules through this env. Do **not** `apply` without the lease guard
and owner approval.
