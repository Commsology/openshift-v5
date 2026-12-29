#!/usr/bin/env bash
# Creates one Windows Server Hyper-V host on an IBM Cloud VPC virtual server (nested virtualization,
# which IBM documents as not supported; verified working on 2026-11-12).
# Adapted from hyper-v/hyper-v-starwind-bm-poc/provision.sh: one server, no domain controller,
# no floating IP. The Administrator password is generated into a file and never printed.
set -euo pipefail

PREFIX="hyperv-mtv"
REGION="eu-de"
ZONE="eu-de-1"
RG="openshift-v5-rg"
VPC="my-vpc"
PGW_SUBNET="worker-subnet-01"
SUBNET_CIDR="10.243.20.0/24"
PROFILE="bx3d-4x20"
IMAGE="ibm-windows-server-2025-full-standard-amd64-18"
CLUSTER_CIDR="10.243.0.0/16"
VPN_CIDR="${VPN_CIDR:?Set VPN_CIDR to the address range of your admin VPN subnet}"
: "${STATE_DIR:?Set STATE_DIR to a private folder for the password and keys, for example export STATE_DIR=\$HOME/hyperv-mtv-state}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

mkdir -p "$STATE_DIR" && chmod 700 "$STATE_DIR"
ibmcloud target -r "$REGION" -g "$RG" >/dev/null

if [ ! -f "$STATE_DIR/admin.pass" ]; then
  umask 077
  printf 'Aa1!%s' "$(openssl rand -base64 24 | tr -d '/+=\n' | cut -c1-20)" > "$STATE_DIR/admin.pass"
fi
if [ ! -f "$STATE_DIR/key" ]; then
  ssh-keygen -q -t rsa -b 4096 -N '' -f "$STATE_DIR/key" -C "$PREFIX"
fi

VPC_ID=$(ibmcloud is vpc "$VPC" --output json | jq -r '.id')
KEY_ID=$(ibmcloud is key-create "$PREFIX-key" @"$STATE_DIR/key.pub" --resource-group-name "$RG" --output json | jq -r '.id')
IMAGE_ID=$(ibmcloud is images --visibility public --output json | jq -r --arg n "$IMAGE" '.[]|select(.name==$n)|.id')
PGW_ID=$(ibmcloud is subnet "$PGW_SUBNET" --output json | jq -r '.public_gateway.id')

SG_ID=$(ibmcloud is security-group-create "$PREFIX-sg" "$VPC_ID" --resource-group-name "$RG" --output json | jq -r '.id')
for port in 22 445 3389 5986; do
  for src in "$CLUSTER_CIDR" "$VPN_CIDR"; do
    ibmcloud is security-group-rule-add "$SG_ID" inbound tcp --port-min "$port" --port-max "$port" --remote "$src" >/dev/null
  done
done
ibmcloud is security-group-rule-add "$SG_ID" outbound icmp_tcp_udp --remote 0.0.0.0/0 >/dev/null

SUBNET_ID=$(ibmcloud is subnet-create "$PREFIX-subnet" "$VPC_ID" --zone "$ZONE" --ipv4-cidr-block "$SUBNET_CIDR" \
  --pgw "$PGW_ID" --resource-group-name "$RG" --output json | jq -r '.id')

# The user data holds the password, so it goes in a private file that is deleted on exit.
UD="$(mktemp)"; trap 'rm -f "$UD"' EXIT; chmod 600 "$UD"
{
  echo '#ps1_sysnative'
  printf "net user Administrator '%s'\n" "$(cat "$STATE_DIR/admin.pass")"
  printf "Set-Content 'C:\\\\ProgramData\\\\ssh\\\\administrators_authorized_keys' '%s'\n" "$(cat "$STATE_DIR/key.pub")"
  cat "$DIR/user-data-body.ps1"
} > "$UD"

ibmcloud is instance-create "$PREFIX-host" "$VPC_ID" "$ZONE" "$PROFILE" "$SUBNET_ID" --image "$IMAGE_ID" \
  --keys "$KEY_ID" --sgs "$SG_ID" --metadata-service true --user-data @"$UD" \
  --resource-group-name "$RG" --output json | jq '{id,name,status}'
