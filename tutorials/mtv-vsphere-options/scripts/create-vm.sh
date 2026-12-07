#!/usr/bin/env bash
# Usage: create-vm.sh <vm name>
# Clones the Fedora template, adds a plain 1 GiB disk (scsi0:1) and a 1 GiB disk that cloud-init
# encrypts with LUKS (scsi0:2), turns on change tracking and attaches a cloud-init disk.
# Needs WORK, SSH_PUB_KEY and LUKS_PASSPHRASE in the environment. Leaves the VM powered off.
set -euo pipefail
VM=$1
DS=workload_share_v0gzt
FOLDER=/IBMCloud/vm/mtv-opt-tutorial
DIR=$(dirname "$0")/../source
mkdir -p "$WORK/cidata-$VM"
VM_NAME=$VM envsubst '$VM_NAME $SSH_PUB_KEY $LUKS_PASSPHRASE' < "$DIR/user-data.tpl" > "$WORK/cidata-$VM/user-data"
VM_NAME=$VM envsubst '$VM_NAME' < "$DIR/meta-data.tpl" > "$WORK/cidata-$VM/meta-data"
rm -f "$WORK/cidata-$VM.iso"
hdiutil makehybrid -iso -joliet -default-volume-name cidata -o "$WORK/cidata-$VM.iso" "$WORK/cidata-$VM" >/dev/null
govc datastore.rm -f -ds $DS "mtv-opt-tutorial/cidata-$VM.iso"
govc datastore.upload -ds $DS "$WORK/cidata-$VM.iso" "mtv-opt-tutorial/cidata-$VM.iso"
govc vm.clone -vm /IBMCloud/vm/perf-test/fedora-cloud-template -folder $FOLDER -ds $DS -on=false -c 2 -m 2048 "$VM"
govc vm.disk.create -vm "$FOLDER/$VM" -name "$VM/plain" -size 1G -ds $DS
govc vm.disk.create -vm "$FOLDER/$VM" -name "$VM/luks" -size 1G -ds $DS
govc vm.change -vm "$FOLDER/$VM" -e ctkEnabled=TRUE -e scsi0:0.ctkEnabled=TRUE -e scsi0:1.ctkEnabled=TRUE -e scsi0:2.ctkEnabled=TRUE
govc device.cdrom.add -vm "$FOLDER/$VM"
govc device.cdrom.insert -vm "$FOLDER/$VM" -device cdrom-3000 -ds $DS "mtv-opt-tutorial/cidata-$VM.iso"
govc device.connect -vm "$FOLDER/$VM" cdrom-3000
