#!/bin/bash
# Lab VPN endpoint + WAN edge router.
#
# Runs with --network host + NET_ADMIN, so XFRM interfaces, routes and the
# forwarding rules land in the HOST kernel: this container turns .122 into the
# site's WAN edge. Traffic from LAN clients behind the clos fabric
# (172.40.40.0/24, reached via the leaf/lan-sw and 10.70.245.120) is forwarded
# into the cloud tunnels, so a real user PC — not just this host — reaches the
# cloud apps. That client hop is the left end of the RCA service path.
#
#   lan-host 172.40.40.92 → leaf/lan-sw → .120 → [.122 = here] → IPsec → cloud NVA → app
#
# One XFRM interface + route per cloud: aws if_id 60 → 10.60/16, azure if_id 61 → 10.61/16.
set -eu

LAB_SUBNETS="${LAB_SUBNETS:-10.70.245.0/24 172.40.40.0/24}"
CLOUD_SUBNETS="10.60.0.0/16 10.61.0.0/16"

setup_if() { # name if_id cidr
  ip link show "$1" >/dev/null 2>&1 || ip link add "$1" type xfrm if_id "$2"
  ip link set "$1" up mtu 1400
  ip route replace "$3" dev "$1"
}
setup_if ipsec-aws 60 10.60.0.0/16
setup_if ipsec-azure 61 10.61.0.0/16

# WAN-edge routing: forward LAN-client traffic into the tunnels. Docker sets the
# FORWARD policy to DROP, so the rules are explicit. -C/-I keeps this idempotent
# across restarts. MSS clamp mirrors the cloud NVAs (design MTU 1400 / MSS 1360).
sysctl -w net.ipv4.ip_forward=1 >/dev/null
for IF in ipsec-aws ipsec-azure; do
  iptables -C FORWARD -o "$IF" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -o "$IF" -j ACCEPT
  iptables -C FORWARD -i "$IF" -j ACCEPT 2>/dev/null || iptables -I FORWARD 1 -i "$IF" -j ACCEPT
  iptables -t mangle -C FORWARD -o "$IF" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1360 2>/dev/null \
    || iptables -t mangle -A FORWARD -o "$IF" -p tcp --tcp-flags SYN,RST SYN -j TCPMSS --set-mss 1360
done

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
