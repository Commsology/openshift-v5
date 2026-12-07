# Hot plug disks and swap ISOs in OpenShift Virtualization

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Add and remove a disk, insert, swap and eject a CD-ROM ISO, and pause the guest agent probe on a running OpenShift Virtualization 5.0 VM, with no restart.

Time: 40 minutes

By the end of this tutorial you will have:

- a running VM that gained a data disk, used it in the guest, and lost it again by editing its spec;
- a CD-ROM ISO inserted, swapped for a second ISO, and ejected;
- the VMI UID and the guest boot time compared before and after, which show the VM never restarted;
- the guest agent probe paused during guest maintenance and resumed;
- a cluster with everything this tutorial created removed.

![Namespace openshift-cnv holds the HyperConverged resource with the DeclarativeHotplugVolumes gate on. Namespace hotplug-demo holds the new VM hotplug-vm with a root disk, an empty CD-ROM tray and a guestAgentPing probe. The DataVolume extra-disk is added to and removed from the running VM, and the DataVolumes iso-core and iso-core64 are inserted, swapped and ejected through the CD-ROM tray.](images/vm-disk-hotplug.drawio.svg)

[Download the diagram](images/vm-disk-hotplug.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The VM `hotplug-vm`, which never restarts during the tutorial (step 2).
2. The 1 GiB blank DataVolume `extra-disk`, which you hot plug and unplug (steps 3 and 4).
3. The two ISO DataVolumes, `iso-core` and `iso-core64`, which you insert, swap and eject (steps 5 to 7).

## Terms used in this page

- **Declarative hot plug**: adding or removing a disk by editing `spec.template.spec` of the `VirtualMachine`. KubeVirt attaches the change to the running VM. The `DeclarativeHotplugVolumes` feature gate turns it on.
- **Hot plug volume**: a volume marked `hotpluggable: true`. Only a DataVolume or a PersistentVolumeClaim can be one. A container disk cannot.
- **VMI**: a `VirtualMachineInstance`, the running copy of a VM. A restart creates a new VMI with a new UID.
- **CD-ROM tray**: a `cdrom` disk declared on the VM with no volume. It gives the guest a drive, `/dev/sr0`. Adding the first tray needs a restart, so the VM in this tutorial has one from the start.
- **Guest agent probe**: a readiness or liveness probe of type `guestAgentPing`. It asks the QEMU guest agent in the guest whether the guest is alive.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- `virtctl` 1.9 or later on your workstation. If `virtctl version --client` fails, download it from the cluster: in the console, select the question mark icon, then **Command line tools**, then the `virtctl` link for your system.
- `envsubst`, `ssh` and `ssh-keygen` on your workstation.
- A cluster that can download two small ISO files from `tinycorelinux.net` over HTTP. The two ISOs are 19 MB and 24 MB.
- About 32 GiB of free space in the `lvms-vg1` thin pool. Volumes are thin, so most of it stays unused.

The tutorial changes no cluster setting: declarative hot plug is on by default in 5.0, and the clean-up step removes only what the steps create. When `virtctl` opens an SSH connection it prints harmless warnings about post-quantum key exchange and about adding the VM to the list of known hosts; ignore them.

<!-- ev: gate-default-on -->

Run the commands from `tutorials/vm-disk-hotplug`. Download the files for this tutorial from this page: [openshift-v5-vm-disk-hotplug.tar.gz](../../openshift-v5-vm-disk-hotplug.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check that declarative hot plug is on

OpenShift Virtualization 5.0 enables the `DeclarativeHotplugVolumes` feature gate by default. The `HyperConverged` resource sets it through `spec.featureGates.declarativeHotplugVolumes`, and the value `true` or unset means on. The old `HotplugVolumes` gate, which is deprecated, is on only when that value is `false`. Read the HyperConverged setting and the gates that KubeVirt received.

```sh
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.featureGates}{"\n"}'
oc get kubevirt kubevirt-kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.configuration.developerConfiguration.featureGates}{"\n"}' | tr ',' '\n' | grep -i hotplug
```

```text
"DeclarativeHotplugVolumes"
```

Look at the output. The first command prints nothing, because no feature gate is set. The second prints `"DeclarativeHotplugVolumes"` and no `HotplugVolumes`.

## Step 2: Create the VM and record its identity

Create an SSH key and apply the manifest. It creates the namespace `hotplug-demo` and a CentOS Stream 9 VM named `hotplug-vm`. The root disk is 30 GiB, cloned from the `centos-stream9` golden image. The VM has an empty CD-ROM tray and a `guestAgentPing` readiness probe, so the VM reports `Ready` only when the guest agent answers.

```sh
ssh-keygen -t ed25519 -N '' -f ~/.ssh/hotplug-demo
export SSH_PUB_KEY="$(cat ~/.ssh/hotplug-demo.pub)"
envsubst < 01-vm.yaml | oc apply -f -
oc wait vm/hotplug-vm -n hotplug-demo --for=condition=Ready --timeout=15m
```

```text
namespace/hotplug-demo created
virtualmachine.kubevirt.io/hotplug-vm created
virtualmachine.kubevirt.io/hotplug-vm condition met
```

Define a helper that runs one command in the guest, wait up to two minutes for the guest's SSH service, and then record the VMI UID and the guest boot time. Later steps compare against these two values.

```sh
vmssh() { virtctl ssh -n hotplug-demo -i ~/.ssh/hotplug-demo -l cloud-user -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$1" vm/hotplug-vm; }
for i in $(seq 1 12); do vmssh true >/dev/null 2>&1 && break; sleep 10; done
VMI_UID=$(oc get vmi hotplug-vm -n hotplug-demo -o jsonpath='{.metadata.uid}')
BOOT=$(vmssh 'uptime -s')
echo "$VMI_UID $BOOT"
vmssh 'lsblk -o NAME,SIZE,TYPE,SERIAL'
```

```text
56810baf-71cd-4d01-9a95-4e03f6e5e312 2026-11-12 10:48:48
NAME    SIZE TYPE SERIAL
sr0    1024M rom  QM00001
vda      30G disk 
├─vda1    1M part 
├─vda2  200M part 
├─vda3    1G part 
└─vda4 28.8G part 
vdb       1M disk 
```

Look at the `lsblk` output. It lists the 30 GiB root disk `vda` with its four partitions, the 1 MiB cloud-init disk `vdb`, and the empty CD-ROM drive `sr0` at 1024M. The VM took about 2.5 minutes to report `Ready`.

## Step 3: Add a disk to the running VM

Create a 1 GiB blank DataVolume. Then add it with a JSON patch that adds one entry to `disks` and one to `volumes`. The volume carries `hotpluggable: true`, and the disk is on the `scsi` bus. A VM has one `virtio-scsi` controller, while each `virtio` bus disk takes one of a limited number of PCIe slots. The `serial` field gives the guest a stable name for the disk.

```sh
oc apply -f 02-data-disk.yaml
oc wait dv/extra-disk -n hotplug-demo --for=condition=Ready --timeout=5m
oc patch vm hotplug-vm -n hotplug-demo --type=json --patch-file 03-add-disk.json
for i in $(seq 1 30); do vmssh 'lsblk -dno SERIAL' | grep -q extradisk && break; sleep 5; done
vmssh 'lsblk -o NAME,SIZE,TYPE,SERIAL'
oc get vmi hotplug-vm -n hotplug-demo -o jsonpath='{range .status.volumeStatus[*]}{.name}{" "}{.target}{" "}{.phase}{"\n"}{end}'
```

```text
datavolume.cdi.kubevirt.io/extra-disk created
datavolume.cdi.kubevirt.io/extra-disk condition met
virtualmachine.kubevirt.io/hotplug-vm patched
NAME    SIZE TYPE SERIAL
sda       1G disk extradisk
sr0    1024M rom  QM00001
vda      30G disk 
├─vda1    1M part 
├─vda2  200M part 
├─vda3    1G part 
└─vda4 28.8G part 
vdb       1M disk 
cloudinit vdb 
extradisk sdb Ready
rootdisk vda 
```

Look at the output. The guest lists a 1 GiB disk named `sda` with the serial `extradisk`, and the VMI volume status shows `extradisk` with the target `sdb` and the phase `Ready`. The target is the name QEMU uses; the guest chose `sda`. Use the serial or the guest name in guest commands, never the target. The disk appeared in the guest within 3 to 8 seconds, and the VM did not restart.

## Step 4: Use the disk and remove it

Format the disk, mount it, write a file, and unmount it. Unmount before you unplug: removing a mounted disk leaves the guest with a failed device. Then remove the disk and the volume with a second patch.

```sh
DEV=$(vmssh "lsblk -dno NAME,SERIAL | awk '\$2==\"extradisk\" {print \"/dev/\" \$1}'")
vmssh "sudo mkfs.xfs -q $DEV && sudo mkdir -p /mnt/extra && sudo mount $DEV /mnt/extra && echo 'written while hot plugged' | sudo tee /mnt/extra/hello.txt && sync && sudo umount /mnt/extra"
oc patch vm hotplug-vm -n hotplug-demo --type=json --patch-file 04-remove-disk.json
for i in $(seq 1 30); do vmssh 'lsblk -dno SERIAL' | grep -q extradisk || break; sleep 5; done
vmssh 'lsblk -o NAME,SIZE,TYPE,SERIAL'
oc get dv extra-disk -n hotplug-demo
```

```text
written while hot plugged
virtualmachine.kubevirt.io/hotplug-vm patched
NAME    SIZE TYPE SERIAL
sr0    1024M rom  QM00001
vda      30G disk 
├─vda1    1M part 
├─vda2  200M part 
├─vda3    1G part 
└─vda4 28.8G part 
vdb       1M disk 
NAME         PHASE       PROGRESS   RESTARTS   AGE
extra-disk   Succeeded   100.0%                19s
```

Look at the output. The guest no longer lists `extradisk`, which took about 1 second. The DataVolume `extra-disk` still exists: unplugging detaches a volume and does not delete it.

## Step 5: Insert a CD-ROM ISO

Import two ISO files into DataVolumes. Then insert the first by adding a `cdrom` volume. The volume name must match the name of the `cdrom` disk in the VM, and the DataVolume must have `hotpluggable: true`. The guest sees the media in the drive it already has. The drive reports the size of the DataVolume, 100M, and not the size of the ISO, so the ISO label identifies the media: the loop waits for the label `Core`.

```sh
oc apply -f 05-isos.yaml
oc wait dv/iso-core dv/iso-core64 -n hotplug-demo --for=condition=Ready --timeout=10m
oc patch vm hotplug-vm -n hotplug-demo --type=json --patch-file 06-insert-iso.json
for i in $(seq 1 30); do vmssh 'sudo blkid -o value -s LABEL /dev/sr0' 2>/dev/null | grep -qx Core && break; sleep 5; done
vmssh 'sudo mkdir -p /mnt/cdrom && sudo mount -o ro /dev/sr0 /mnt/cdrom && sudo blkid -o value -s LABEL /dev/sr0 && ls /mnt/cdrom'
```

```text
datavolume.cdi.kubevirt.io/iso-core created
datavolume.cdi.kubevirt.io/iso-core64 created
datavolume.cdi.kubevirt.io/iso-core condition met
datavolume.cdi.kubevirt.io/iso-core64 condition met
virtualmachine.kubevirt.io/hotplug-vm patched
Core
boot
```

Look at the output. The label is `Core` and the mount lists the files of the first ISO. Both ISO imports finished in under 3 minutes.

## Step 6: Swap the ISO

Unmount the first ISO, then change the volume to name the second DataVolume. The VM has one `cdrom` volume, so the change replaces the media. The label changes from `Core` to `CorePure64`, which proves the swap.

```sh
vmssh 'sudo umount /mnt/cdrom'
oc patch vm hotplug-vm -n hotplug-demo --type=json --patch-file 07-swap-iso.json
for i in $(seq 1 30); do vmssh 'sudo blkid -o value -s LABEL /dev/sr0' 2>/dev/null | grep -qx CorePure64 && break; sleep 5; done
vmssh 'sudo mount -o ro /dev/sr0 /mnt/cdrom && sudo blkid -o value -s LABEL /dev/sr0 && ls /mnt/cdrom'
```

```text
virtualmachine.kubevirt.io/hotplug-vm patched
CorePure64
boot
```

Look at the output. The label is `CorePure64` and the mount lists the files of the second ISO.

## Step 7: Eject the ISO

Unmount the ISO, then remove the `cdrom` volume. The empty tray stays in the VM. After the eject, `lsblk` still shows `sr0` at 100M, so `lsblk` does not show the eject. `blkid` finds no file system and exits with code 2, and reading the drive fails with `No medium found`.

```sh
vmssh 'sudo umount /mnt/cdrom'
oc patch vm hotplug-vm -n hotplug-demo --type=json --patch-file 08-eject-iso.json
for i in $(seq 1 30); do vmssh 'sudo blkid /dev/sr0' >/dev/null 2>&1 || break; sleep 5; done
vmssh 'sudo blkid /dev/sr0; echo "blkid rc=$?"; sudo dd if=/dev/sr0 of=/dev/null bs=2048 count=1 2>&1 | head -n 1'
oc get dv -n hotplug-demo
```

```text
virtualmachine.kubevirt.io/hotplug-vm patched
blkid rc=2
dd: failed to open '/dev/sr0': No medium found
NAME              PHASE       PROGRESS   RESTARTS   AGE
extra-disk        Succeeded   100.0%                74s
hotplug-vm-root   Succeeded   100.0%                3m34s
iso-core          Succeeded   100.0%                55s
iso-core64        Succeeded   100.0%                55s
```

Look at the output. `blkid` prints nothing and `rc=2`, and `dd` reports `No medium found`. Both ISO DataVolumes still exist.

## Step 8: Confirm that the VM never restarted

Compare the VMI UID and the boot time with the values from step 2, and read the VM's `RestartRequired` condition.

```sh
echo "$VMI_UID $BOOT"
echo "$(oc get vmi hotplug-vm -n hotplug-demo -o jsonpath='{.metadata.uid}') $(vmssh 'uptime -s')"
oc get vm hotplug-vm -n hotplug-demo -o jsonpath='{.status.conditions[?(@.type=="RestartRequired")]}{"\n"}'
```

```text
56810baf-71cd-4d01-9a95-4e03f6e5e312 2026-11-12 10:48:48
56810baf-71cd-4d01-9a95-4e03f6e5e312 2026-11-12 10:48:48
```

Look at the output. The two lines are identical, and the third command prints nothing, so the VM has no pending restart. The `RestartRequired` condition never appeared during steps 3 to 7.

## Step 9: Pause the guest agent probe

During a guest update the guest agent can be down for a while. A `guestAgentPing` liveness probe then makes the kubelet restart the pod, which destroys the VM. Red Hat documents the annotation `kubevirt.io/pause-guest-agent-probes` on the VMI: while it is set, `virt-launcher` answers every `guestAgentPing` probe with success. The annotation affects only `guestAgentPing` probes, takes effect within seconds, stays until you remove it, and is not carried to a new VMI after a restart.

<!-- ev: probe-pause-docs -->

This VM has a readiness probe, which marks the VM `Unready` and never restarts it, so the demonstration is safe. Set the annotation, stop the guest agent as a guest update would, and read the VMI conditions after 30 seconds.

```sh
oc annotate vmi hotplug-vm -n hotplug-demo kubevirt.io/pause-guest-agent-probes=true
oc get vmi hotplug-vm -n hotplug-demo -o jsonpath='{.metadata.annotations.kubevirt\.io/pause-guest-agent-probes}{"\n"}'
vmssh 'sudo systemctl stop qemu-guest-agent'
sleep 30
oc get vmi hotplug-vm -n hotplug-demo -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
```

```text
virtualmachineinstance.kubevirt.io/hotplug-vm annotated
true
Ready=True
DataVolumesReady=True
LiveMigratable=False
StorageLiveMigratable=True
```

Look at the conditions. While the agent is stopped the VMI has no `AgentConnected` condition at all, and `Ready` is still `True`. It stayed `True` for the 30 seconds. Now remove the annotation and read the conditions again. The probe resumes, the guest agent is still stopped, and `Ready` turned `False` within about 34 seconds. Start the agent, and `Ready` and `AgentConnected` return to `True`.

```sh
oc annotate vmi hotplug-vm -n hotplug-demo kubevirt.io/pause-guest-agent-probes-
sleep 30
oc get vmi hotplug-vm -n hotplug-demo -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
vmssh 'sudo systemctl start qemu-guest-agent'
oc wait vmi/hotplug-vm -n hotplug-demo --for=condition=Ready --timeout=2m
```

```text
virtualmachineinstance.kubevirt.io/hotplug-vm annotated
Ready=False
DataVolumesReady=True
LiveMigratable=False
StorageLiveMigratable=True
virtualmachineinstance.kubevirt.io/hotplug-vm condition met
```

## Clean-up

Delete the namespace with the VM, the DataVolumes and their volumes. Remove the SSH key from your workstation. The tutorial changed no cluster setting, so read the `HyperConverged` feature gates again and confirm that they are as in step 1.

```sh
oc delete namespace hotplug-demo --wait=true
rm -f ~/.ssh/hotplug-demo ~/.ssh/hotplug-demo.pub
unset SSH_PUB_KEY VMI_UID BOOT DEV
unset -f vmssh
oc get pv | grep hotplug-demo
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.featureGates}{"\n"}'
```

```text
namespace "hotplug-demo" deleted
```

Look at the output. The `grep` finds nothing, and the feature gates are as in step 1.

## Next steps

- Read [Hot-plug virtual disks to running VMs](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virtual_disks/virt-hot-plugging-virtual-disks.adoc) for the web console flow and the `virtctl addvolume` and `virtctl removevolume` commands.
- Read [Insert a CD-ROM ISO image into a live virtual machine](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virtual_disks/virt-inserting-cd-roms-in-virtual-machines.adoc) for the console flow.
- Read the [KubeVirt hotplug volumes guide](https://kubevirt.io/user-guide/storage/hotplug_volumes/) for LUNs and the number of free VirtIO ports.

## Where these come from

- [Hot-plug virtual disks to running VMs (OpenShift 5.0)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virtual_disks/virt-hot-plugging-virtual-disks.adoc)
- [Insert a CD-ROM ISO image into a live virtual machine (OpenShift 5.0)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virtual_disks/virt-inserting-cd-roms-in-virtual-machines.adoc)
- [KubeVirt hotplug volumes guide](https://kubevirt.io/user-guide/storage/hotplug_volumes/)
