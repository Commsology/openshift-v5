#!/usr/bin/env bash
# Restart one VM in mt-demo and print the seconds from the restart request until
# SSH answers in the new guest. Usage: MT_DIR=<folder with the key> restart-and-time.sh <vm>
set -euo pipefail
vm="$1"
start=$(date +%s)
virtctl restart -n mt-demo "$vm" >/dev/null
sleep 5
until virtctl ssh -n mt-demo -i "${MT_DIR:?set MT_DIR}/mt-demo" -l cloud-user \
  -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" \
  -c true "vm/$vm" >/dev/null 2>&1; do sleep 2; done
echo "downtime_seconds: $(( $(date +%s) - start ))"
