#!/usr/bin/env bash
# Usage: check-guest.sh <vm name>
# Lists the disks of a migrated VM, opens its LUKS disk with LUKS_PASSPHRASE and prints the marker file.
# Needs WORK and LUKS_PASSPHRASE in the environment and runs against the namespace mtv-opt-demo.
set -euo pipefail
VM=$1
SSH=(virtctl ssh -n mtv-opt-demo -i "$WORK/mtv-opt" -l migrate -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -t "-o IdentitiesOnly=yes")
for i in {1..30}; do
  "${SSH[@]}" -c "lsblk -dn -o NAME,SIZE,FSTYPE" "vm/$VM" && break
  sleep 10
done
"${SSH[@]}" -c "D=\$(sudo blkid -t TYPE=crypto_LUKS -o device); echo luks-device: \${D:-none}; if [ -n \"\$D\" ]; then printf %s '$LUKS_PASSPHRASE' | sudo cryptsetup open \"\$D\" optcheck - && sudo mount /dev/mapper/optcheck /mnt && cat /mnt/marker.txt && sudo umount /mnt && sudo cryptsetup close optcheck; fi" "vm/$VM"
