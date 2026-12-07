#!/bin/sh
# Run one command inside a VM in hs-demo over SSH.
# Usage: scripts/guest.sh <vm-name> '<command>'
# Needs HS_DIR to point at the folder that holds the key hs-demo.
exec virtctl ssh -n hs-demo -i "$HS_DIR/hs-demo" -l fedora \
  -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" \
  -c "$2" "vm/$1" 2>/dev/null </dev/null
