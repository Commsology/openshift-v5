#!/usr/bin/env bash
# UNSUPPORTED section. Detaches every disk of a copy appliance VM that belongs to a source VM (keeping the file),
# then destroys the appliance VMs. Without the detach, destroying the VM deletes the attached source disk.
set -euo pipefail
for vm in $(govc find /IBMCloud/vm -type m -name 'forklift-copy*'); do
  govc device.info -vm "$vm" 'disk-*' | awk '/^Name:/{n=$2} /^ *File:/{if ($0 ~ /appl-cold|vddk-up|novddk/) print n}' | while read -r d; do
    echo "detaching $d from $vm"
    govc device.remove -keep -vm "$vm" "$d"
  done
  govc vm.power -off -force "$vm" || true
  govc vm.destroy "$vm"
done
