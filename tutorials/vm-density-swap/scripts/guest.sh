#!/bin/sh
# Run one command inside a VM in dens-demo over SSH.
# Usage: scripts/guest.sh <vm-name> '<command>'
# Needs DS_DIR to point at the folder that holds the key dens-demo.
exec virtctl ssh -n dens-demo -i "$DS_DIR/dens-demo" -l fedora \
  -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" \
  -c "$2" "vm/$1" 2>/dev/null </dev/null
