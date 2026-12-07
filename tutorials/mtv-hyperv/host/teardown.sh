#!/usr/bin/env bash
# Deletes everything provision.sh created, in reverse order, then the local password and key.
set -uo pipefail
: "${STATE_DIR:?Set STATE_DIR to the folder you gave provision.sh}"
PREFIX="hyperv-mtv"
ibmcloud target -r eu-de -g openshift-v5-rg >/dev/null
host_id() { ibmcloud is instances --output json | jq -r --arg n "$PREFIX-host" '.[]|select(.name==$n)|.id'; }
VSI=$(host_id)
[ -n "$VSI" ] && ibmcloud is instance-delete "$VSI" -f
for i in $(seq 1 90); do [ -z "$(host_id)" ] && break; sleep 20; done
SN=$(ibmcloud is subnets --output json | jq -r --arg n "$PREFIX-subnet" '.[]|select(.name==$n)|.id')
[ -n "$SN" ] && ibmcloud is subnet-delete "$SN" -f
SG=$(ibmcloud is security-groups --output json | jq -r --arg n "$PREFIX-sg" '.[]|select(.name==$n)|.id')
[ -n "$SG" ] && ibmcloud is security-group-delete "$SG" -f
KEY=$(ibmcloud is keys --output json | jq -r --arg n "$PREFIX-key" '.[]|select(.name==$n)|.id')
[ -n "$KEY" ] && ibmcloud is key-delete "$KEY" -f
rm -r "$STATE_DIR"
