# GCP lab environment (parity with `../aws`)

Mirrors the AWS/Azure fault lab on GCP: VPC + subnet (flow logs on), firewall
zones, Cloud Router (BGP seam telemetry), e2-micro app/data hosts (auto-stop),
and an opt-in strongSwan NVA for the private IPsec seam. **Cost control is the
first resource** (a billing budget with 50/80/100% alerts).

## Cost posture (read first)
- **e2-micro** app/data hosts — free-tier eligible in `us-west1`/`us-central1`/
  `us-east1`; `pd-standard` disks; **no public IPs**.
- **Auto-stop** at 12:00 UTC via an instance schedule policy (the AWS-EventBridge
  analog). Hosts are started on demand for a test window, stopped after.
- **Cloud NAT** and any load balancer are **opt-in** (`enable_nat=true`, separate
  LB module) — billed hourly, so bring them up only for a fidelity window and
  destroy after. Nothing billed sits idle.
- **Managed Cloud VPN is deliberately NOT used** (bills per-tunnel-hour); the
  private seam is an NVA VM running strongSwan, exactly like AWS.
- A `$20/month` billing budget with threshold alerts is the runaway tripwire.

## Inputs you must supply (see `variables.tf`)
- `project_number` — `gcloud projects describe <id> --format='value(projectNumber)'`
- `billing_account_id` — `gcloud billing projects describe <id> --format='value(billingAccountName)'`
  (strip the `billingAccounts/` prefix)
- `psk_secret_id` — Secret Manager secret holding the IPsec PSK (only if you
  enable the `vpn_nva` module). Never put the PSK in tfvars or git.

## Auth note (consumer GCP account)
This project is under a **personal Gmail account with no organization**, so
service-account *keys* are blocked by the `iam.disableServiceAccountKeyCreation`
managed policy and can't be overridden. The poller therefore authenticates with
an **authorized-user ADC credential** (`gcloud auth application-default login`),
not an SA key — see `deployment/docker/cloud-ingest/gcp.py`. Terraform here uses
your normal `gcloud`/ADC login.

## Apply
```bash
terraform init                # add backend.hcl for GCS state, like AWS's S3
terraform plan  -var project_number=... -var billing_account_id=...
terraform apply -var project_number=... -var billing_account_id=...
```

## ⚠️ Reconciliation with the 2026-07-15 demo build
A minimal set was hand-built (gcloud) to prove telemetry flows end-to-end:
`correlix-vpc`, subnet `correlix-usw1` (10.62.10.0/24), firewall rules, and a
stopped `correlix-gcp-app-01` e2-micro. This IaC describes the **same topology**
under the production names (`correlix-app-host-01`, etc.). Before `apply`, either
`terraform import` the existing VPC/subnet/firewall, or delete the demo network
first — otherwise apply conflicts on the already-existing `correlix-vpc`. The
demo VM is a separate name and is harmless (stopped).
