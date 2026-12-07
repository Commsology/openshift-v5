#!/usr/bin/env bash
# Print the guest's view of one VM in mt-demo: boot time, BIOS version, PCI device
# count and a checksum of the PCI vendor and device list, interface names and the
# checksum of the data file. Usage: MT_DIR=<folder with the key> guest-state.sh <vm>
set -euo pipefail
vm="$1"
virtctl ssh -n mt-demo -i "${MT_DIR:?set MT_DIR}/mt-demo" -l cloud-user \
  -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" \
  -c 'echo "boot: $(uptime -s)"; echo "bios: $(cat /sys/class/dmi/id/bios_version)"; echo "pci_devices: $(ls /sys/bus/pci/devices | wc -l)"; echo "pci_list_md5: $(for d in /sys/bus/pci/devices/*; do echo "$(basename $d) $(cat $d/vendor) $(cat $d/device)"; done | md5sum | cut -c1-12)"; echo "nics: $(ip -br link | awk "\$1 != \"lo\" {print \$1}" | tr "\n" " ")"; echo "data: $(sha256sum /var/lib/mt-data.txt | cut -c1-16)"' \
  "vm/$vm" 2>/dev/null
