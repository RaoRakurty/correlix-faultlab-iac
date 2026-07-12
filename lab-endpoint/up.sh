#!/bin/bash
# Render swanctl config (both clouds) and start the permanent lab VPN endpoint.
# strongSwan merges repeated top-level sections, so the per-cloud files concatenate.
set -eu
cd "$(dirname "$0")"
PEER_AWS=${PEER_AWS:-$(cd ../environments/lab/aws 2>/dev/null && ~/.local/bin/terraform output -raw nva_public_ip 2>/dev/null || cat .peerip-aws)}
umask 077
echo "$PEER_AWS" > .peerip-aws
sed -e "s|__PEER__|$PEER_AWS|" -e "s|__PSK__|$(cat .psk-aws)|" swanctl-aws.conf > .swanctl-rendered.conf
if [ -f .psk-azure ] && [ -n "${PEER_AZURE:-$(cat .peerip-azure 2>/dev/null || true)}" ]; then
  PEER_AZURE=${PEER_AZURE:-$(cat .peerip-azure)}
  echo "$PEER_AZURE" > .peerip-azure
  sed -e "s|__PEER_AZURE__|$PEER_AZURE|" -e "s|__PSK_AZURE__|$(cat .psk-azure)|" swanctl-azure.conf >> .swanctl-rendered.conf
fi
docker compose up -d --build
sleep 8
docker exec correlix-lab-vpn swanctl --list-sas | grep -E 'ESTABLISHED|INSTALLED' || true
