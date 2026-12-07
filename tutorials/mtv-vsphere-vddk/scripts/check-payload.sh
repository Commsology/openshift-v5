#!/usr/bin/env bash
# Usage: check-payload.sh <vm name>   Prints the checksum the migrated guest recorded. Needs WORK in the environment.
set -euo pipefail
oc wait vmi/"$1" -n mtv-vddk-demo --for=condition=Ready --timeout=10m
for i in $(seq 1 30); do
  virtctl ssh -n mtv-vddk-demo -i "$WORK/mtv-demo" -l migrate -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -t "-o IdentitiesOnly=yes" -c "cat /var/tmp/payload.sha256" vm/"$1" && break
  sleep 10
done
