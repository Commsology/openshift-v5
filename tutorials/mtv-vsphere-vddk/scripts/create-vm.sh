#!/usr/bin/env bash
# Usage: create-vm.sh <vm name> <on|off>
# Clones the Fedora template with a cloud-init disk. Needs WORK, SSH_PUB_KEY and PAYLOAD_TOKEN in the environment.
set -euo pipefail
VM=$1
DS=workload_share_v0gzt
DIR=$(dirname "$0")/../source
mkdir -p "$WORK/cidata-$VM"
VM_NAME=$VM envsubst < "$DIR/user-data.tpl" > "$WORK/cidata-$VM/user-data"
VM_NAME=$VM envsubst < "$DIR/meta-data.tpl" > "$WORK/cidata-$VM/meta-data"
rm -f "$WORK/cidata-$VM.iso"
hdiutil makehybrid -iso -joliet -default-volume-name cidata -o "$WORK/cidata-$VM.iso" "$WORK/cidata-$VM" >/dev/null
govc datastore.rm -f -ds $DS "mtv-vddk-tutorial/cidata-$VM.iso"
govc datastore.upload -ds $DS "$WORK/cidata-$VM.iso" "mtv-vddk-tutorial/cidata-$VM.iso"
govc vm.clone -vm /IBMCloud/vm/perf-test/fedora-cloud-template -folder /IBMCloud/vm/mtv-vddk-tutorial -ds $DS -on=false -c 2 -m 2048 "$VM"
govc device.cdrom.add -vm "/IBMCloud/vm/mtv-vddk-tutorial/$VM"
govc device.cdrom.insert -vm "/IBMCloud/vm/mtv-vddk-tutorial/$VM" -device cdrom-3000 -ds $DS "mtv-vddk-tutorial/cidata-$VM.iso"
govc device.connect -vm "/IBMCloud/vm/mtv-vddk-tutorial/$VM" cdrom-3000
if [ "$2" = on ]; then govc vm.power -on "/IBMCloud/vm/mtv-vddk-tutorial/$VM"; fi
