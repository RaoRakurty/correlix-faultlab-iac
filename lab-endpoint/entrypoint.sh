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
# keyingtries=0 + start_action=start + dpd_action=restart keep the tunnel up forever
wait $CHARON
