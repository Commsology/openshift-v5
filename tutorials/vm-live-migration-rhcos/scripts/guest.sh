#!/bin/sh
# Run one command inside a VM in mig-demo over SSH.
# Usage: scripts/guest.sh <vm-name> '<command>'
# Needs MG_DIR to point at the folder that holds the key mig-demo.
exec virtctl ssh -n mig-demo -i "$MG_DIR/mig-demo" -l fedora \
  -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" \
  -c "$2" "vm/$1" 2>/dev/null </dev/null
