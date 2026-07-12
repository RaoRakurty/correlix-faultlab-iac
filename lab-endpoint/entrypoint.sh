#!/bin/bash
# Lab VPN endpoint: runs with --network host + NET_ADMIN, so XFRM interfaces/routes
# are created in the HOST kernel and the whole host can reach the clouds.
set -eu

# Route-based interfaces: one per cloud (AWS if_id 60; Azure if_id 61 added later)
ip link show ipsec-aws >/dev/null 2>&1 || ip link add ipsec-aws type xfrm if_id 60
ip link set ipsec-aws up mtu 1400
ip route replace 10.60.0.0/16 dev ipsec-aws

# strongSwan manages no routes itself (we own them above)
mkdir -p /etc/strongswan.d
cat > /etc/strongswan.d/lab-endpoint.conf <<EOF
charon-systemd {
  install_routes = no
}
EOF

/usr/sbin/charon-systemd &
CHARON=$!
sleep 3
swanctl --load-all

# Watchdog: DPD/start_action alone do NOT re-initiate after a failed attempt
# (proven by NVA-reboot test 2026-07-12: charon gave up while the peer rebooted).
# Re-initiate whenever no SA is ESTABLISHED; cheap no-op when the tunnel is up.
(
  while sleep 20; do
    if ! swanctl --list-sas 2>/dev/null | grep -q ESTABLISHED; then
      echo "[watchdog] no established SA - initiating"
      swanctl --initiate --child aws --timeout 30 2>&1 | tail -1 || true
    fi
  done
) &
wait $CHARON
