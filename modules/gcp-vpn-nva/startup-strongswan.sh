#!/usr/bin/env bash
# strongSwan NVA bootstrap (GCP) — parity with the AWS NVA user-data.
# Responder-only: the lab always initiates; this end terminates + forwards.
# The PSK is fetched from Secret Manager at boot via the VM service account —
# never baked into metadata, state, or git.
set -euo pipefail
exec > >(tee /var/log/correlix-nva-boot.log) 2>&1

MD="http://metadata.google.internal/computeMetadata/v1/instance/attributes"
hdr=(-H "Metadata-Flavor: Google")
LAB_PUBLIC_IP="$(curl -s "${hdr[@]}" "$MD/lab-public-ip")"
LAB_CIDRS="$(curl -s "${hdr[@]}" "$MD/lab-cidrs")"
PSK_SECRET_ID="$(curl -s "${hdr[@]}" "$MD/psk-secret-id")"

# 1) IP forwarding (belt-and-suspenders; can_ip_forward is set on the instance)
sysctl -w net.ipv4.ip_forward=1
echo 'net.ipv4.ip_forward=1' > /etc/sysctl.d/60-nva.conf

# 2) strongSwan
export DEBIAN_FRONTEND=noninteractive
apt-get update -y
apt-get install -y strongswan strongswan-swanctl iptables

# 3) PSK from Secret Manager (requires roles/secretmanager.secretAccessor)
TOKEN="$(curl -s "${hdr[@]}" \
  http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token \
  | python3 -c 'import sys,json;print(json.load(sys.stdin)["access_token"])')"
PSK="$(curl -s -H "Authorization: Bearer $TOKEN" \
  "https://secretmanager.googleapis.com/v1/${PSK_SECRET_ID}/versions/latest:access" \
  | python3 -c 'import sys,json,base64;print(base64.b64decode(json.load(sys.stdin)["payload"]["data"]).decode())')"

# 4) swanctl config (responder; local subnets = the VPC, remote = the lab CIDRs)
LOCAL_TS="10.62.0.0/16"
REMOTE_TS="${LAB_CIDRS//,/ ,}"
cat > /etc/swanctl/conf.d/lab.conf <<EOF
connections {
  lab {
    version = 2
    local_addrs  = %any
    remote_addrs = ${LAB_PUBLIC_IP}
    local  { auth = psk; id = %any }
    remote { auth = psk; id = ${LAB_PUBLIC_IP} }
    children {
      lab {
        local_ts  = ${LOCAL_TS}
        remote_ts = ${REMOTE_TS}
        start_action = trap
        dpd_action   = restart
        esp_proposals = aes256-sha256-modp2048
      }
    }
    proposals = aes256-sha256-modp2048
  }
}
secrets { ike-lab { secret = "${PSK}" } }
EOF
chmod 600 /etc/swanctl/conf.d/lab.conf

# 5) NAT east-west return so lab-sourced flows reach the app/data subnet
iptables -t nat -A POSTROUTING -s "${LAB_CIDRS%%,*}" -d 10.62.0.0/16 -j MASQUERADE || true

systemctl enable strongswan
systemctl restart strongswan
swanctl --load-all || true
echo "correlix NVA bootstrap complete"
