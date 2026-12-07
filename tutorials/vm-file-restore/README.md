# Restore one file into a running OpenShift VM guest

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Use the File Restore Operator in OpenShift Virtualization 5.0 to bring one deleted file back from a VM snapshot into the running VM, with no full restore.

Time: 30 minutes

By the end of this tutorial you will have:

- a guest prepared for the File Restore Operator, with its helper installed;
- a `VirtualMachineSnapshot` and the `VolumeSnapshot` behind it;
- one deleted file restored into the running VM with a `VirtualMachineFileRestore` resource;
- a checksum that matches the original, and newer data in the guest that was not rolled back;
- a cluster with everything this tutorial created removed.

![Namespace openshift-cnv holds the File Restore Operator and its ConfigMap. Namespace file-restore-demo holds the new VM restore-demo. A VirtualMachineSnapshot of the VM creates a VolumeSnapshot. A VirtualMachineFileRestore names that VolumeSnapshot, and the operator makes a temporary PVC from it, hot-plugs the PVC into the VM and copies one file.](images/vm-file-restore.drawio.svg)

[Download the diagram](images/vm-file-restore.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The VM `restore-demo`, with the `filerestore` helper installed in the guest (steps 2 to 4).
2. The `VirtualMachineSnapshot` `before-delete` (step 5).
3. The `VolumeSnapshot` that the snapshot creates for the root disk (step 5).
4. The `VirtualMachineFileRestore` `restore-important`, which names the `VolumeSnapshot` and the file (step 7).
5. The temporary PVC `restore-important-restore`, which the operator hot-plugs into the VM and removes when the restore finishes (step 7).

## Terms used in this page

- **File Restore Operator**: an operator that ships with OpenShift Virtualization 5.0. It is Technology Preview. It restores files from a VolumeSnapshot or a PVC into a running VM.
- **VirtualMachineFileRestore**: the resource that asks for one restore. It names the target VM, the source snapshot and the path of the file or directory.
- **Hot plug**: adding a disk to a running VM without a restart. The operator hot-plugs a copy of the snapshot, copies the file from it, and unplugs it.
- **Helper**: a script the operator runs in the guest over SSH, as the user `filerestore`. You install it once per VM.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- `virtctl` 1.9 or later on your workstation. If `virtctl version --client` fails, download it from the cluster: in the console, select the question mark icon, then **Command line tools**, then the `virtctl` link for your system.
- `envsubst`, `ssh` and `ssh-keygen` on your workstation.
- A storage class with VolumeSnapshot support. `lvms-vg1` has it.
- About 70 GiB of free space in the `lvms-vg1` thin pool: the VM disk is 30 GiB, and the restore makes a temporary 30 GiB copy of the snapshot. Volumes are thin, so most of it stays unused.
- A guest whose root file system is ext4, xfs or LVM. The helper does not support btrfs, so Fedora cloud images, which use btrfs, do not work. This page uses CentOS Stream 9, which uses xfs.

There is no feature gate to turn on: the operator is part of OpenShift Virtualization. The console has no file restore action in 5.0.0: the row menu on the VM's Snapshots tab offers only Create VirtualMachine, Restore VirtualMachine from snapshot and Delete snapshot. Every step uses the command line. When `virtctl` opens an SSH connection it prints harmless warnings about post-quantum key exchange and about adding the VM to the list of known hosts; ignore them.

<!-- ev: no-feature-gate -->
<!-- ev: no-console-flow -->

Run the commands from `tutorials/vm-file-restore`. Download the files for this tutorial from this page: [openshift-v5-vm-file-restore.tar.gz](../../openshift-v5-vm-file-restore.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check the operator

Check that the operator is running and that its `FileRestoreOperator` resource reports available.

```sh
oc get deployment vm-file-restore-operator-controller-manager -n openshift-cnv
oc get filerestoreoperator -n openshift-cnv -o jsonpath='{range .items[0].status.conditions[*]}{.type}={.status}{"\n"}{end}'
```

```text
NAME                                          READY   UP-TO-DATE   AVAILABLE   AGE
vm-file-restore-operator-controller-manager   1/1     1            1           20h
Available=True
Progressing=False
Degraded=False
Upgradeable=True
```

Look at the conditions. `Available` is `True` and `Degraded` is `False`.

## Step 2: Create the VM

Create an SSH key for the guest, load it into the manifest and apply. The manifest creates the namespace `file-restore-demo` and a CentOS Stream 9 VM named `restore-demo` whose root disk is cloned from the `centos-stream9` golden image. The disk is 30 GiB because the golden image is that size. The login user is `cloud-user`. Cloud-init installs `rsync`, which the helper needs.

<!-- ev: flow-and-helper -->

```sh
ssh-keygen -t ed25519 -N '' -f ~/.ssh/file-restore-demo
export SSH_PUB_KEY="$(cat ~/.ssh/file-restore-demo.pub)"
envsubst < 01-vm.yaml | oc apply -f -
oc wait vm/restore-demo -n file-restore-demo --for=condition=Ready --timeout=15m
```

```text
namespace/file-restore-demo created
virtualmachine.kubevirt.io/restore-demo created
virtualmachine.kubevirt.io/restore-demo condition met
```

## Step 3: Install the helper in the guest

The operator stores the helper scripts and its own SSH public key in a ConfigMap. Copy the scripts into the guest and run the setup script with the key. It creates the `filerestore` user, allows only the helper to run as root for that user, and needs no internet access. The first loop waits up to two minutes for the guest's SSH service, which starts after the VM reports ready. The `chown` is needed because the setup script refuses files that root does not own.

```sh
vmssh() { virtctl ssh -n file-restore-demo -i ~/.ssh/file-restore-demo -l cloud-user -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$1" vm/restore-demo; }
for i in $(seq 1 12); do vmssh true >/dev/null 2>&1 && break; sleep 10; done
mkdir -p /tmp/linux-helpers
oc get configmap vm-file-restore-operator-ssh -n openshift-cnv -o jsonpath="{.binaryData['linux-helpers\.tar']}" | base64 --decode | tar -xf - -C /tmp/linux-helpers/
OPERATOR_KEY=$(oc get configmap vm-file-restore-operator-ssh -n openshift-cnv -o jsonpath='{.data.ssh-publickey}')
virtctl scp -n file-restore-demo -i ~/.ssh/file-restore-demo -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" --recursive /tmp/linux-helpers cloud-user@vm/restore-demo:/tmp/
vmssh "sudo chown -R root:root /tmp/linux-helpers && sudo bash /tmp/linux-helpers/setup.sh '$OPERATOR_KEY'"
vmssh 'findmnt -no FSTYPE /; command -v rsync'
```

```text
Setting up VM for file restore operator...
Creating filerestore user...
  Created user with group: wheel
Setting up SSH directory...
Installing SSH public key...
  Key installed in new authorized_keys (command-restricted)
Configuring passwordless sudo...
  Sudoers configured: /etc/sudoers.d/filerestore
Installing filerestore.sh helper script...
  Installed: /usr/local/bin/filerestore.sh

Setup complete! Verifying...
  User: uid=1001(filerestore) gid=1001(filerestore) groups=1001(filerestore),10(wheel)
  SSH key: 1 key(s) installed
  Sudoers: filerestore ALL=(ALL) NOPASSWD: /usr/local/bin/filerestore.sh
  Helper script: /usr/local/bin/filerestore.sh (executable)

VM is ready for file restore operations!
xfs
/usr/bin/rsync
```

Look at the last two lines. The file system type is `xfs` or `ext4`, and `rsync` has a path.

## Step 4: Write the data to protect

Write a random 8 MiB file and a small text file, and record the checksum of the file on your workstation.

```sh
vmssh 'mkdir -p data && dd if=/dev/urandom of=data/important.bin bs=1M count=8 && echo "version 1" > data/config.txt && sync'
SUM=$(vmssh 'sha256sum data/important.bin' | cut -d' ' -f1)
echo "$SUM"
```

```text
8+0 records in
8+0 records out
8388608 bytes (8.4 MB, 8.0 MiB) copied, 0.0155467 s, 540 MB/s
c206dd2e8b8c15dd4ec68d1fcaf100e11080e3560320900caa2a67a5409286e2
```

The last line is the SHA-256 checksum of `important.bin`. It is the value to match after the restore.

## Step 5: Take the snapshot and find its VolumeSnapshot

Take a `VirtualMachineSnapshot` of the running VM. It creates one `VolumeSnapshot` for the root disk. The restore names the `VolumeSnapshot`, not the `VirtualMachineSnapshot`, so read its name from the snapshot content.

```sh
oc apply -f 02-snapshot.yaml
oc wait vmsnapshot/before-delete -n file-restore-demo --for=jsonpath='{.status.readyToUse}'=true --timeout=10m
CONTENT=$(oc get vmsnapshot before-delete -n file-restore-demo -o jsonpath='{.status.virtualMachineSnapshotContentName}')
export VOLUME_SNAPSHOT=$(oc get virtualmachinesnapshotcontent "$CONTENT" -n file-restore-demo -o jsonpath='{.status.volumeSnapshotStatus[0].volumeSnapshotName}')
echo "$VOLUME_SNAPSHOT"
oc get volumesnapshot "$VOLUME_SNAPSHOT" -n file-restore-demo
```

```text
virtualmachinesnapshot.snapshot.kubevirt.io/before-delete created
virtualmachinesnapshot.snapshot.kubevirt.io/before-delete condition met
vmsnapshot-6a27f503-c23c-47b6-b0e1-4375877edec8-volume-rootdisk
NAME                                                              READYTOUSE   SOURCEPVC           RESTORESIZE   SNAPSHOTCLASS
vmsnapshot-6a27f503-c23c-47b6-b0e1-4375877edec8-volume-rootdisk   true         restore-demo-root   30Gi          lvms-vg1
```

Look at the last output. The `VolumeSnapshot` shows `READYTOUSE` as `true`.

## Step 6: Delete one file and change another

Delete `important.bin`, as if by mistake. Change `config.txt`, and add a new file. After the restore, these changes must still be there: the restore must not roll the guest back.

```sh
vmssh 'rm data/important.bin && echo "version 2" > data/config.txt && dd if=/dev/urandom of=data/newer.bin bs=1M count=1 && sync'
NEWER=$(vmssh 'sha256sum data/newer.bin' | cut -d' ' -f1)
vmssh 'ls -l data'
```

```text
1+0 records in
1+0 records out
1048576 bytes (1.0 MB, 1.0 MiB) copied, 0.0022865 s, 459 MB/s
total 1028
-rw-r--r--. 1 cloud-user cloud-user      10 Nov 12 09:23 config.txt
-rw-r--r--. 1 cloud-user cloud-user 1048576 Nov 12 09:23 newer.bin
```

## Step 7: Restore the file

Apply a `VirtualMachineFileRestore` that names the target VM, the `VolumeSnapshot` and the path of the file. The operator makes a temporary volume from the snapshot, and `lvms-vg1` creates a volume only when a pod uses it, so the volume waits and the restore stays in `Hotplugging`. The operator has no setting to change that. Ask for the volume at once by annotating its PVC while the restore waits. Annotating the DataVolume does nothing.

```sh
envsubst < 03-restore.yaml | oc apply -f -
for i in $(seq 1 60); do oc get pvc restore-important-restore -n file-restore-demo >/dev/null 2>&1 && break; sleep 2; done
oc annotate pvc restore-important-restore -n file-restore-demo cdi.kubevirt.io/storage.bind.immediate.requested=true
```

```text
virtualmachinefilerestore.filerestore.kubevirt.io/restore-important created
persistentvolumeclaim/restore-important-restore annotated
```

Then wait for the restore to finish and read the result.

```sh
oc wait virtualmachinefilerestore/restore-important -n file-restore-demo --for=jsonpath='{.status.phase}'=Succeeded --timeout=10m
oc get virtualmachinefilerestore restore-important -n file-restore-demo -o jsonpath='{.status.phase}{" "}{.status.restoredFilesCount}{"\n"}'
oc get datavolume,pvc -n file-restore-demo
```

```text
virtualmachinefilerestore.filerestore.kubevirt.io/restore-important condition met
Succeeded 1
NAME                                           PHASE       PROGRESS   RESTARTS   AGE
datavolume.cdi.kubevirt.io/restore-demo-root   Succeeded   100.0%                2m36s

NAME                                      STATUS   VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS
persistentvolumeclaim/restore-demo-root   Bound    pvc-...  30Gi       RWO            lvms-vg1
```

Look at the phase and the count. The phase is `Succeeded` and `restoredFilesCount` is `1`. With the volume annotated straight away, the restore went from the apply to `Succeeded` in about 20 seconds, through `Hotplugging`, `WaitingForAttachment`, `Restoring` and `Cleanup`. The last command lists only the VM's own volume: the operator removed the temporary copy of the snapshot when it finished.

`oc wait` stops only on `Succeeded` and does not stop when a restore fails, so a failed restore makes it run until the timeout. Read the reason with `oc get virtualmachinefilerestore restore-important -n file-restore-demo -o jsonpath='{.status.errorMessage}'`. The phase moves through `Init`, `Hotplugging`, `WaitingForAttachment`, `SSHConnecting`, `Restoring` and `Cleanup`, and the failure text says which one stopped.

## Step 8: Check the result

Check the checksum of the restored file, then check that the changes from step 6 are still in place.

```sh
vmssh "cd data && echo '$SUM  important.bin' | sha256sum -c - && echo '$NEWER  newer.bin' | sha256sum -c - && cat config.txt"
```

```text
important.bin: OK
newer.bin: OK
version 2
```

Look at the output. `important.bin` and `newer.bin` both report `OK`, and `config.txt` still says `version 2`. The snapshot held `version 1`, so the guest was not rolled back: only the one file came from the snapshot.

## Clean-up

Delete the namespace with the VM, the snapshot and the restore resource. Remove the SSH key and the files on your workstation. The operator and its ConfigMap stay as they were.

```sh
oc delete namespace file-restore-demo --wait=true
rm -r /tmp/linux-helpers
rm -f ~/.ssh/file-restore-demo ~/.ssh/file-restore-demo.pub
unset SSH_PUB_KEY OPERATOR_KEY SUM NEWER CONTENT VOLUME_SNAPSHOT
unset -f vmssh
oc get pv | grep file-restore-demo
oc get volumesnapshotcontent | grep file-restore-demo
```

```text
namespace "file-restore-demo" deleted
No resources found
```

Look at the output. The `grep` commands find nothing.

## Next steps

- Read the [upstream project](https://github.com/kubevirt/vm-file-restore-operator) for manual mode. If you leave out `sourcePath`, the operator mounts the snapshot read-only in the guest at `/backup-<snapshot name>` and keeps it there until you delete the resource, so you can browse and copy files yourself.
- Read [Recover individual files from virtual machine backups](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/backup_restore/virt-recovering-individual-files-from-vm-backups.adoc) for the separate OADP feature that restores files from Velero backups in a browser or over SSH.

## Where these come from

- [File Restore Operator (upstream project)](https://github.com/kubevirt/vm-file-restore-operator)
- [Recover individual files from virtual machine backups (OADP)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/backup_restore/virt-recovering-individual-files-from-vm-backups.adoc)
