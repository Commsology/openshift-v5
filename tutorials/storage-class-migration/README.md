# Migrate an OpenShift VM disk to IBM Cloud file storage

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Move the disk of a stopped OpenShift Virtualization 5.0 VM from LVM Storage to an IBM Cloud file share, and prove with a checksum that the data moved.

Time: 1 hour

This is part 2 of 2. Part 1, [Install the IBM Cloud File Storage CSI driver on OpenShift](file-csi.md), creates the `ibmc-vpc-file-vm` storage class that this page migrates to.

By the end of this tutorial you will have:

- a `VirtualMachineStorageMigrationPlan` that moves a VM disk to the storage class `ibmc-vpc-file-vm` and keeps the original volume until the copy is proven;
- a new PVC on an IBM Cloud file share, checked in the cluster and in IBM Cloud;
- a checksum of a file that is the same before and after the move;
- a cluster with the VM, both PVCs and the share removed.

![Inside the namespace migrate-demo, a stopped VM uses the PVC migrate-demo-root on lvms-vg1. A plan and a migration create the DataVolume migrate-demo-root-file, which clones the first PVC into the new PVC migrate-demo-root-file on the storage class ibmc-vpc-file-vm. That storage class and the IBM Cloud File Storage CSI driver come from part 1, and the driver provisions the storage class. The new PVC is backed by a 32 GiB file share in a zone of an IBM Cloud VPC.](images/storage-class-migration.drawio.svg)

[Download the diagram](images/storage-class-migration.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The VM `migrate-demo`, stopped for the migration (steps 1 to 3).
2. The PVC `migrate-demo-root` on `lvms-vg1`, which the migration keeps (step 1).
3. The plan and migration `migrate-demo-to-file` (steps 4 and 5).
4. The DataVolume `migrate-demo-root-file`, which clones the source disk (step 5).
5. The PVC `migrate-demo-root-file` on `ibmc-vpc-file-vm`, which the VM uses after the move (steps 5 to 7).
6. The 32 GiB file share in IBM Cloud that backs the new PVC (step 6).

## Terms used in this page

- **Storage class migration**: copying a VM disk from a PVC in one storage class to a new PVC in another, and pointing the VM at the new PVC.
- **VirtualMachineStorageMigrationPlan**: the resource that names the VM, each disk to move and the PVC to create for it.
- **VirtualMachineStorageMigration**: the resource that starts one run of a plan.
- **Offline migration**: migration of a stopped VM. CDI copies the disk. Migration of a running VM is a live migration and needs a second node.
- **keepSource**: the plan setting that leaves the original PVC in place after the copy.

## Before you begin

You need:

- Part 1 finished up to step 8, and the first block of its "Clean-up" section run, with the driver running and the storage class `ibmc-vpc-file-vm` present. Part 1 shows the cost of the shares.
- `oc` logged in to your cluster as a cluster administrator.
- `virtctl` 1.9 or later, and `envsubst`, `ssh` and `ssh-keygen` on your workstation.
- `ibmcloud` logged in with the `vpc-infrastructure` plugin, to check the share. `<RESOURCE_GROUP>` in the commands is the resource group in which part 1 made the driver create shares.
- About 30 GiB free in the `lvms-vg1` thin pool. The copy needs a 32 GiB file share in IBM Cloud, which costs about USD 0.60 for 24 hours at list price, and the tutorial removes it within the hour.

A running VM can change storage class only by live migration, and a live migration needs a second node. The cluster in this tutorial has one node, so this page migrates a stopped VM. For a stopped VM the migration controller creates a DataVolume that clones the source PVC into the target class, and then points the VM at the new PVC. In 5.0 the console plan wizard clears the option that keeps the original volumes, and Red Hat lists a known issue (CNV-98287): a `MultiNamespaceVirtualMachineStorageMigration` can report `Completed` before it copies any data, and then delete the source PVCs. This page uses the plan's `keepSource` setting and checks the copy itself.

<!-- ev: offline-path -->
<!-- ev: known-issue -->
<!-- ev: console-default -->

Run the commands from `tutorials/storage-class-migration`. Download the files for this tutorial from this page: [openshift-v5-storage-class-migration.tar.gz](../../openshift-v5-storage-class-migration.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Create the VM

Create an SSH key for the guest, load it into the manifest and apply. The manifest creates the namespace `migrate-demo` and a CentOS Stream 9 VM named `migrate-demo`. Its root disk, 30 GiB, is cloned from the `centos-stream9` golden image onto `lvms-vg1` as a separate `DataVolume` named `migrate-demo-root`, which the VM then uses. The login user is `cloud-user`.

> [!CAUTION]
> **Migrate only disks that are standalone DataVolumes or PVCs.** On OpenShift Virtualization 5.0.0, a VM whose root disk came from `dataVolumeTemplates` with a `sourceRef` lost its data in this migration. The migration built the new disk from the golden image again instead of from the VM's own disk, then reported `Completed`, and the VM booted with none of its data. Check how a VM's disks were created before you migrate it, and always compare data after the move, as step 7 does.

```sh
ssh-keygen -t ed25519 -N '' -f ~/.ssh/migrate-demo
export SSH_PUB_KEY="$(cat ~/.ssh/migrate-demo.pub)"
envsubst < migrate/01-vm.yaml | oc apply -f -
oc wait vm/migrate-demo -n migrate-demo --for=condition=Ready --timeout=15m
oc get pvc -n migrate-demo
```

```text
NAME                STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
migrate-demo-root   Bound    pvc-92589a1d-c8fc-4f05-ba71-da698d0f2b86   30Gi       RWO            lvms-vg1       <unset>                 2m40s
```

Look at the output. The PVC `migrate-demo-root` is `Bound`, `30Gi`, with the storage class `lvms-vg1`.

## Step 2: Write the data and record its checksum

Wait for the guest's SSH service, write a random 64 MiB file and a text file, and record the checksum on your workstation. The wait loop allows two minutes because SSH starts after the VM reports ready.

```sh
vmssh() { virtctl ssh -n migrate-demo -i ~/.ssh/migrate-demo -l cloud-user -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$1" vm/migrate-demo; }
for i in $(seq 1 12); do vmssh true >/dev/null 2>&1 && break; sleep 10; done
vmssh 'mkdir -p data && dd if=/dev/urandom of=data/payload.bin bs=1M count=64 && echo "before migration" > data/note.txt && sync'
SUM=$(vmssh 'sha256sum data/payload.bin' | cut -d' ' -f1)
echo "$SUM"
```

```text
64+0 records in
64+0 records out
67108864 bytes (67 MB, 64 MiB) copied, 0.122465 s, 548 MB/s
832ccc6602db37527f025ebf9934f8741039dd7c8277cc66c7eabbfbf8aba494
```

The last line is the SHA-256 checksum of `payload.bin`. It is the value to match after the migration.

## Step 3: Stop the VM

Stop the VM and wait until it has no running instance. A stopped VM keeps its disk and its configuration.

```sh
virtctl stop migrate-demo -n migrate-demo
oc wait vmi/migrate-demo -n migrate-demo --for=delete --timeout=5m
oc get vm migrate-demo -n migrate-demo
```

```text
VM migrate-demo was scheduled to stop
virtualmachineinstance.kubevirt.io/migrate-demo condition met
NAME           AGE     STATUS    READY
migrate-demo   3m13s   Stopped   False
```

Look at the output. The VM's `STATUS` is `Stopped`.

## Step 4: Create the migration plan

Create a plan that moves the volume `rootdisk` to a new PVC named `migrate-demo-root-file` in the class `ibmc-vpc-file-vm`, with access mode `ReadWriteMany` and volume mode `Filesystem`. The plan sets `retentionPolicy: keepSource`, so the original PVC stays. NFS shares do not support block mode, so the plan names the mode instead of leaving it to be chosen.

```sh
oc apply -f migrate/02-plan.yaml
oc get virtualmachinestoragemigrationplan migrate-demo-to-file -n migrate-demo -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
```

```text
virtualmachinestoragemigrationplan.migrations.kubevirt.io/migrate-demo-to-file created
Ready=True plan is ready
Progressing=False no storage migrations found
```

Look at the output. The plan lists no `Critical` condition.

## Step 5: Run the migration

Create the migration, which starts the copy. The driver creates a 32 GiB file share for the new PVC. The copy took about 7 minutes. Wait for the target DataVolume to finish before you trust the migration's own `Completed`: the migration object is the one that can report done before it copies.

```sh
oc apply -f migrate/03-migration.yaml
for i in $(seq 1 60); do oc get datavolume migrate-demo-root-file -n migrate-demo >/dev/null 2>&1 && break; sleep 5; done
oc wait datavolume/migrate-demo-root-file -n migrate-demo --for=jsonpath='{.status.phase}'=Succeeded --timeout=30m
oc wait virtualmachinestoragemigration/migrate-demo-to-file -n migrate-demo --for=jsonpath='{.status.phase}'=Completed --timeout=10m
oc get virtualmachinestoragemigration migrate-demo-to-file -n migrate-demo -o jsonpath='{.status.phase}{" "}{.status.completedMigrations}{"\n"}'
```

```text
virtualmachinestoragemigration.migrations.kubevirt.io/migrate-demo-to-file created
datavolume.cdi.kubevirt.io/migrate-demo-root-file condition met
virtualmachinestoragemigration.migrations.kubevirt.io/migrate-demo-to-file condition met
Completed ["migrate-demo"]
```

Look at the output. The DataVolume is `Succeeded`, the migration phase is `Completed` and `completedMigrations` lists `migrate-demo`.

## Step 6: Check where the disk is

Check which PVC the VM now uses, the storage class of both PVCs, and the file share in IBM Cloud.

```sh
oc get vm migrate-demo -n migrate-demo -o jsonpath='{range .spec.template.spec.volumes[*]}{.name}{" "}{.dataVolume.name}{.persistentVolumeClaim.claimName}{"\n"}{end}'
oc get pvc -n migrate-demo
ibmcloud is shares --resource-group-name <RESOURCE_GROUP>
```

```text
rootdisk migrate-demo-root-file
cloudinit
NAME                     STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS       AGE
migrate-demo-root        Bound    pvc-92589a1d-c8fc-4f05-ba71-da698d0f2b86   30Gi       RWO            lvms-vg1           10m
migrate-demo-root-file   Bound    pvc-c8a2c640-a5c7-4694-8d58-61338648fea7   32Gi       RWX            ibmc-vpc-file-vm   7m21s
ID                                          Name                                       Lifecycle state   Zone      Profile   Size(GB)   Resource group    Allowed Access Protocols
r010-dac8962d-...   pvc-c8a2c640-a5c7-4694-8d58-61338648fea7   stable            eu-de-1   dp2       32         openshift-v5-rg   nfs4
```

Look at the output. The volume `rootdisk` names `migrate-demo-root-file`. That PVC is `Bound`, `32Gi`, `RWX` and `ibmc-vpc-file-vm`: the migration rounds the size up for file storage. The PVC `migrate-demo-root` is still there with `lvms-vg1`. The share list shows one share of 32 GiB with profile `dp2` in `eu-de-1`.

## Step 7: Start the VM and compare the checksum

Start the VM from the new disk, wait for SSH, and compare the checksum with the one from step 2.

```sh
virtctl start migrate-demo -n migrate-demo
oc wait vm/migrate-demo -n migrate-demo --for=condition=Ready --timeout=15m
for i in $(seq 1 12); do vmssh true >/dev/null 2>&1 && break; sleep 10; done
vmssh "cd data && echo '$SUM  payload.bin' | sha256sum -c - && cat note.txt"
vmssh 'findmnt -no SOURCE,FSTYPE /'
```

```text
VM migrate-demo was scheduled to start
virtualmachine.kubevirt.io/migrate-demo condition met
payload.bin: OK
before migration
/dev/vda4 xfs
```

Look at the output. `payload.bin` reports `OK` and `note.txt` says `before migration`: the data survived the move. Inside the guest the root file system is `/dev/vda4` (`xfs`); the guest cannot see that the disk image now sits on an NFS share. Step 6 showed that the VM's volume names the PVC on the share.

## Clean-up

Delete the namespace. It removes the VM, its two PVCs and the plan. The reclaim policy of the file storage class is `Delete`, so the driver deletes the 32 GiB share. Remove the SSH key and the shell function, then check that no share is left.

```sh
oc delete namespace migrate-demo --wait=true
for i in $(seq 1 60); do [ "$(ibmcloud is shares --resource-group-name <RESOURCE_GROUP> --output json | jq length)" = "0" ] && break; sleep 10; done
rm -f ~/.ssh/migrate-demo ~/.ssh/migrate-demo.pub
unset SSH_PUB_KEY SUM
unset -f vmssh
ibmcloud is shares --resource-group-name <RESOURCE_GROUP>
oc get pv | grep -c migrate-demo
```

```text
namespace "migrate-demo" deleted
No file shares found
0
```

Look at the output. The share list is empty and the count is `0`.

The driver, the storage class, the node labels and the service ID from part 1 are still in place. Remove them with the last block of the "Clean-up" section in [part 1](file-csi.md#clean-up).

## Next steps

- Read [Migrate a VM disk to a different storage class](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virtual_disks/virt-migrating-storage-class.adoc) for the console steps and for running VMs.
- Read [File Storage for VPC profiles](https://cloud.ibm.com/docs/vpc?topic=vpc-file-storage-profiles) to choose a larger share size or more IOPS.

## Where these come from

- [Migrate a VM disk to a different storage class (OpenShift 5.0)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virtual_disks/virt-migrating-storage-class.adoc)
- [File Storage for VPC profiles](https://cloud.ibm.com/docs/vpc?topic=vpc-file-storage-profiles)
