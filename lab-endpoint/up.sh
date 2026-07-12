#!/bin/bash
# Render swanctl config (peer IP from terraform output, PSK from .psk-aws) and start
# the permanent lab->cloud VPN endpoint container.
set -eu
cd "$(dirname "$0")"
PEER=${1:-$(cd ../environments/lab/aws && ~/.local/bin/terraform output -raw nva_public_ip)}
umask 077
sed -e "s|__PEER__|$PEER|" -e "s|__PSK__|$(cat .psk-aws)|" swanctl-aws.conf > .swanctl-rendered.conf
docker compose up -d --build
sleep 5
docker exec correlix-lab-vpn swanctl --list-sas
