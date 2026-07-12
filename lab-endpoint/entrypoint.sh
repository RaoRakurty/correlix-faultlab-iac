#!/bin/bash
# Lab VPN endpoint: runs with --network host + NET_ADMIN, so XFRM interfaces/routes
# are created in the HOST kernel and the whole host can reach the clouds.
# One XFRM interface + route per cloud: aws if_id 60 -> 10.60/16, azure if_id 61 -> 10.61/16.
set -eu

setup_if() { # name if_id cidr
  ip link show "$1" >/dev/null 2>&1 || ip link add "$1" type xfrm if_id "$2"
  ip link set "$1" up mtu 1400
  ip route replace "$3" dev "$1"
}
setup_if ipsec-aws 60 10.60.0.0/16
setup_if ipsec-azure 61 10.61.0.0/16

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
# (proven by NVA-reboot test 2026-07-12). Per-child: re-initiate any configured
# child with no ESTABLISHED IKE_SA. Cheap no-op when tunnels are up.
(
  while sleep 20; do
    for child in aws azure; do
      swanctl --list-conns 2>/dev/null | grep -q "^$child:" || continue
      if ! swanctl --list-sas --ike "$child" 2>/dev/null | grep -q ESTABLISHED; then
        echo "[watchdog] $child: no established SA - initiating"
        swanctl --initiate --child "$child" --timeout 30 2>&1 | tail -1 || true
      fi
    done
  done
) &
wait $CHARON
