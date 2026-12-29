# Run incremental VM backups in OpenShift Virtualization

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Turn on incremental VM backup in OpenShift Virtualization 5.0, take a full and an incremental backup of a running VM, and restore them to check the data.

Time: 1 hour

By the end of this tutorial you will have:

- the `incrementalBackup` feature gate on, with a selector that picks the VMs that track changed blocks;
- a full and an incremental push backup of a running VM, made with `VirtualMachineBackup` and `VirtualMachineBackupTracker` resources;
- a size comparison of the two backups, on a cluster whose storage driver has no snapshot-diff support;
- a new VM restored from the backup chain, whose file checksums match the original;
- a cluster with the feature gate off and everything this tutorial created removed.

![Namespace openshift-cnv holds the HyperConverged resource with the incrementalBackup gate turned on. Namespace cbt-demo holds the VM cbt-demo, its backup tracker, the full and incremental VirtualMachineBackup resources that write QCOW2 files to the backup-target volume, a toolbox pod that rebases and converts the files to disk.img on restore-target, and the restored VM cbt-restored.](images/incremental-vm-backup.drawio.svg)

[Download the diagram](images/incremental-vm-backup.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The `incrementalBackup` gate in the `HyperConverged` resource, with a selector for VMs labelled `cbt=true` (step 1).
2. The VM `cbt-demo`, which tracks changed blocks (steps 2, 3 and 5).
3. The tracker `cbt-demo-tracker`, which stores the latest checkpoint of the VM (step 4).
4. The backups `backup-full` and `backup-incr`, which name the tracker (steps 4 and 6).
5. The 40 GiB filesystem PVC `backup-target`, which holds the QCOW2 files (step 4).
6. The pod `toolbox`, which compares the files and runs `qemu-img` (steps 6 and 7).
7. The volume `restore-target`, which holds the restored raw disk `disk.img` (step 7).
8. The VM `cbt-restored`, started from the restored disk (step 8).

## Terms used in this page

- **Changed block tracking (CBT)**: a record, kept by QEMU, of which disk blocks changed since the last backup. KubeVirt creates a thin QCOW2 overlay on each tracked disk to hold it.
- **Checkpoint**: a marker for the moment of a backup. The next incremental backup copies the blocks that changed after it.
- **Tracker**: a `VirtualMachineBackupTracker` resource. It stores the latest checkpoint for one VM and one backup solution.
- **Push mode**: a backup mode that writes QCOW2 files to a filesystem PVC. Pull mode instead exposes the data over HTTPS for another tool to read.
- **Feature gate**: a switch in the `HyperConverged` resource for a feature that is not generally available. This one is alpha (developer preview) and off by default.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- `virtctl` 1.9 or later on your workstation. If `virtctl version --client` fails, download it from the cluster: in the console, select the question mark icon, then **Command line tools**, then the `virtctl` link for your system.
- `envsubst`, `ssh` and `ssh-keygen` on your workstation.
- A default storage class that gives filesystem-mode volumes, such as `lvms-vg1`. No snapshot support or CSI changed block tracking is needed.
- About 100 GiB of free space in the `lvms-vg1` thin pool. Volumes are thin, so most of it stays unused.

Run the commands from `tutorials/incremental-vm-backup`. Download the files for this tutorial from this page: [openshift-v5-incremental-vm-backup.tar.gz](../../openshift-v5-incremental-vm-backup.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Turn on incremental backup

Save the current `HyperConverged` spec so that clean-up can check the cluster went back to it. Then turn on the `incrementalBackup` gate and select VMs that carry the label `cbt=true`.

```sh
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec}' > /tmp/hco-spec-before.json
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type merge --patch-file 01-hco-enable.yaml
oc get kubevirt -n openshift-cnv -o jsonpath='{.items[0].spec.configuration.developerConfiguration.featureGates}{"\n"}'
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
```

```text
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
["CPUManager","DecentralizedLiveMigration","DeclarativeHotplugVolumes","ExternalNetResourceInjection","HostDevices","HypervStrictCheck","IncrementalBackup","KubevirtSeccompProfile","RebootPolicy","Snapshot","Template","UtilityVolumes"]
ReconcileComplete=True
Available=True
Progressing=False
Degraded=False
Upgradeable=True
VirtNetworkResourcesInjectorReady=True
```

Look at the output. The `KubeVirt` feature gates list includes `IncrementalBackup` and `UtilityVolumes`: the `HyperConverged` gate switches on both. The conditions list has no `TaintedConfiguration` entry. The operator raises that condition only for its JSON patch annotations, not for feature gates.

<!-- ev: gate-field -->
<!-- ev: gate-utility-volumes -->
<!-- ev: taint-only-annotations -->

## Step 2: Create the VM

Create an SSH key for the guest, load it into the manifest and apply. The manifest creates the namespace `cbt-demo` and a Fedora VM named `cbt-demo` whose root disk is cloned from the `fedora` golden image. The VM label `cbt=true` matches the selector from step 1.

```sh
ssh-keygen -t ed25519 -N '' -f ~/.ssh/cbt-demo
export SSH_PUB_KEY="$(cat ~/.ssh/cbt-demo.pub)"
envsubst < 02-vm.yaml | oc apply -f -
oc wait vm/cbt-demo -n cbt-demo --for=condition=Ready --timeout=15m
oc get vmi cbt-demo -n cbt-demo -o jsonpath='{.status.changedBlockTracking}{"\n"}'
```

```text
namespace/cbt-demo created
virtualmachine.kubevirt.io/cbt-demo created
virtualmachine.kubevirt.io/cbt-demo condition met
{"state":"Enabled"}
```

Look at the last line. The `state` field is `Enabled`: the VM has a QCOW2 overlay and tracks changed blocks. If it shows `PendingRestart`, restart the VM with `virtctl restart cbt-demo -n cbt-demo`, wait for it to be ready and run the last command again. A VM that was already running when it began to match the selector needs the restart.

<!-- ev: cbt-states -->

## Step 3: Write the first data in the guest

Define a helper that runs one command in a guest over SSH. Then write a 64 MiB random file and record its checksum on your workstation.

```sh
vmssh() { virtctl ssh -n cbt-demo -i ~/.ssh/cbt-demo -l fedora -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$1" "vm/${2:-cbt-demo}"; }
vmssh 'mkdir -p data && dd if=/dev/urandom of=data/one.bin bs=1M count=64 && sync'
SUM1=$(vmssh 'sha256sum data/one.bin' | cut -d' ' -f1)
echo "$SUM1"
```

```text
64+0 records in
64+0 records out
67108864 bytes (67 MB, 64 MiB) copied, 0.133506 s, 503 MB/s
25b750ec01943be81727b8606230880c7e7d4fa0f27f5f2961fa252cf4cfe378
```

The last line is the SHA-256 checksum of `one.bin`. It is the value to match after the restore.

## Step 4: Take the full backup

Create a 40 GiB filesystem PVC for the backups and a tracker for the VM. The full backup is not sparse: it takes the whole size of the VM's 30 GiB disk, so a smaller PVC fails with `No space left on device`. Then apply a `VirtualMachineBackup` in push mode that names the tracker. A tracker with no checkpoint gives a full backup.

```sh
oc apply -f 03-backup-target.yaml
oc apply -f 04-backup-full.yaml
oc wait vmbackup/backup-full -n cbt-demo --for=condition=Complete --timeout=15m
oc get vmbackup backup-full -n cbt-demo -o jsonpath='{.status.type}{"\n"}{.status.checkpointName}{"\n"}'
oc get vmbackuptracker cbt-demo-tracker -n cbt-demo -o jsonpath='{.status.latestCheckpoint}{"\n"}'
```

```text
persistentvolumeclaim/backup-target created
virtualmachinebackuptracker.backup.kubevirt.io/cbt-demo-tracker created
virtualmachinebackup.backup.kubevirt.io/backup-full created
virtualmachinebackup.backup.kubevirt.io/backup-full condition met
Full
backup-full-2026-11-12_13-20-21
{"creationTime":"2026-11-12T13:20:21Z","name":"backup-full-2026-11-12_13-20-21","volumes":[{"diskTarget":"vda","volumeName":"rootdisk"}]}
```

Look at the output. The `type` is `Full`, and the full backup took 18 seconds. The checkpoint name in the backup status is the same as the `name` inside the tracker's `latestCheckpoint`: the tracker now holds the starting point for the next backup.

`oc wait` waits for `Complete` and does not stop when a backup fails, so a failed backup makes it run until the timeout. Read the reason with `oc get vmbackup backup-full -n cbt-demo -o jsonpath='{.status.conditions}'`; a failed backup shows `Failed` as `True`.

<!-- ev: tracker-full -->
<!-- ev: push-target-filesystem -->

## Step 5: Change data in the guest

Write a second, 16 MiB file and record its checksum.

```sh
vmssh 'dd if=/dev/urandom of=data/two.bin bs=1M count=16 && sync'
SUM2=$(vmssh 'sha256sum data/two.bin' | cut -d' ' -f1)
echo "$SUM2"
```

```text
16+0 records in
16+0 records out
16777216 bytes (17 MB, 16 MiB) copied, 0.0325543 s, 515 MB/s
a5301bccdc5c6dd4b62ce65d2bffd46e2cbee234adc5e00c94b97c63f61ffc0b
```

## Step 6: Take the incremental backup and compare sizes

Apply a second backup that names the same tracker. The tracker's checkpoint makes it incremental. Then start a pod that mounts the backup volume and compare the files.

```sh
oc apply -f 05-backup-incremental.yaml
oc wait vmbackup/backup-incr -n cbt-demo --for=condition=Complete --timeout=15m
oc get vmbackup backup-incr -n cbt-demo -o jsonpath='{.status.type}{"\n"}'
export LAUNCHER_IMAGE=$(oc get deploy virt-operator -n openshift-cnv -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="VIRT_LAUNCHER_IMAGE")].value}')
envsubst < 06-toolbox.yaml | oc apply -f -
oc wait pod/toolbox -n cbt-demo --for=condition=Ready --timeout=10m
oc exec -n cbt-demo toolbox -- sh -c 'du -sh /backup/cbt-demo/*; ls -l /backup/cbt-demo/*'
```

```text
virtualmachinebackup.backup.kubevirt.io/backup-incr created
virtualmachinebackup.backup.kubevirt.io/backup-incr condition met
Incremental
pod/toolbox created
pod/toolbox condition met
31G	/backup/cbt-demo/backup-full-2026-11-12_13-20-21
30M	/backup/cbt-demo/backup-incr-2026-11-12_13-20-57
```

Look at the `du` lines. The full backup used 31 GiB, the whole 30 GiB disk. The incremental backup used 30 MiB: the 16 MiB file plus the guest's own file system updates. It took 2 seconds. The backup type in the status is `Incremental`.

<!-- ev: incremental-chain -->

## Step 7: Restore the chain into a new disk

Link the incremental file to the full file, then convert the chain to a raw disk image on the `restore-target` volume. The `rebase` command changes the incremental file, so run it once.

```sh
oc exec -n cbt-demo toolbox -- sh -c '
FULL=$(ls /backup/cbt-demo/backup-full-*/backup-full-rootdisk.qcow2)
INCR=$(ls /backup/cbt-demo/backup-incr-*/backup-incr-rootdisk.qcow2)
qemu-img rebase -u -F qcow2 -b "$FULL" -f qcow2 "$INCR"
qemu-img info --backing-chain "$INCR"
qemu-img convert -p -f qcow2 -O raw "$INCR" /restore/disk.img
ls -ls /restore'
```

```text
image: /backup/cbt-demo/backup-incr-2026-11-12_13-20-57/backup-incr-rootdisk.qcow2
virtual size: 30 GiB (32212254720 bytes)
disk size: 29.5 MiB
backing file: /backup/cbt-demo/backup-full-2026-11-12_13-20-21/backup-full-rootdisk.qcow2

image: /backup/cbt-demo/backup-full-2026-11-12_13-20-21/backup-full-rootdisk.qcow2
virtual size: 30 GiB (32212254720 bytes)
disk size: 30 GiB
total 888836
888836 -rw-r--r--. 1 qemu qemu 32212254720 Nov 12 13:21 disk.img
```

Look at `qemu-img info`. It lists the incremental file first and the full file as its backing file. `ls` shows `disk.img` with an apparent size of 30 GiB and far fewer blocks allocated.

<!-- ev: restore-method -->

## Step 8: Start the restored VM and compare the checksums

Remove the pod so that nothing else uses the volume. Start a second VM from the restored disk and compare the checksums from steps 3 and 5.

```sh
oc delete pod toolbox -n cbt-demo
envsubst < 07-restored-vm.yaml | oc apply -f -
oc wait vm/cbt-restored -n cbt-demo --for=condition=Ready --timeout=15m
vmssh "cd data && echo '$SUM1  one.bin' | sha256sum -c - && echo '$SUM2  two.bin' | sha256sum -c -" cbt-restored
```

```text
pod "toolbox" deleted from cbt-demo namespace
virtualmachine.kubevirt.io/cbt-restored created
virtualmachine.kubevirt.io/cbt-restored condition met
one.bin: OK
two.bin: OK
```

Look at the last two lines. Both files report `OK`: the restored VM holds the data written before the full backup and the data written before the incremental backup.

## Clean-up

Delete the namespace with the VMs, volumes, backups and tracker, remove the SSH key, and turn the feature gate and the selector off. Then check that the `HyperConverged` spec is the one saved in step 1.

```sh
oc delete namespace cbt-demo --wait=true
rm -f ~/.ssh/cbt-demo ~/.ssh/cbt-demo.pub
unset SSH_PUB_KEY LAUNCHER_IMAGE SUM1 SUM2
unset -f vmssh
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type merge --patch-file 09-hco-disable.yaml
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec}' | diff - /tmp/hco-spec-before.json && echo "HyperConverged spec matches"
oc get kubevirt -n openshift-cnv -o jsonpath='{.items[0].spec.configuration.developerConfiguration.featureGates}{"\n"}'
oc get pv | grep cbt-demo
rm -f /tmp/hco-spec-before.json
```

```text
namespace "cbt-demo" deleted
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
HyperConverged spec matches
["CPUManager","DecentralizedLiveMigration","DeclarativeHotplugVolumes","ExternalNetResourceInjection","HostDevices","HypervStrictCheck","KubevirtSeccompProfile","RebootPolicy","Snapshot","Template"]
```

Look at the output. The `diff` prints nothing and the message `HyperConverged spec matches` appears. The `KubeVirt` feature gates no longer include `IncrementalBackup` or `UtilityVolumes`. The `grep` finds no volume of the tutorial.

<!-- ev: gate-reversible -->

## Next steps

- Read the [KubeVirt incremental backup enhancement](https://github.com/kubevirt/enhancements/blob/main/veps/sig-storage/25-incremental-backup/vep.md) for pull mode, which serves the changed blocks of a running VM over HTTPS, and for the known limits of the alpha release.
- Read the [HyperConverged cluster configuration](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/docs/cluster-configuration.md) for selecting VMs by namespace label instead of VM label.

## Where these come from

- [KubeVirt incremental backup enhancement](https://github.com/kubevirt/enhancements/blob/main/veps/sig-storage/25-incremental-backup/vep.md)
- [HyperConverged cluster configuration](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/docs/cluster-configuration.md)
