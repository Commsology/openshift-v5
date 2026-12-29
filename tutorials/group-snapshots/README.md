# Snapshot a multi-disk VM with a volume group snapshot

<!-- evidence: executed where=odf-mzr1 date=2026-11-14 -->

Take one volume group snapshot of a running VM's two data disks on ODF, compare it with two single snapshots, and restore the group.

Time: 1 hour

By the end of this tutorial you will have:

- a `VolumeGroupSnapshot` of the two data disks of a running VM, selected by label, on the ODF CephFS driver;
- a comparison showing that the disks of the group hold the same moment and that two single snapshots do not;
- every disk of the group restored to new PVCs and attached to a second VM;
- a cluster with everything this tutorial created removed.

![Namespace openshift-storage holds the CephFS controller pod with its ex-csi-snapshotter sidecar and the VolumeGroupSnapshotClass. Namespace vgs-demo holds the new VM vgs-vm with two disks. One request creates the VolumeGroupSnapshot vgs-vm-group and its member snapshots, and two requests create single-data1 and single-data2. Both sets are restored to four PVCs that the new VM vgs-check reads.](images/group-snapshots.drawio.svg)

[Download the diagram](images/group-snapshots.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The VM `vgs-vm` with the data disks `data1` and `data2`, which a writer script fills with a rising counter (steps 2 and 3).
2. The `VolumeGroupSnapshot` `vgs-vm-group`, taken in one request (step 4). It uses the grey `VolumeGroupSnapshotClass` that ODF installed.
3. The member snapshots that the group creates, one for each disk (step 4).
4. The two single snapshots `single-data1` and `single-data2`, taken one after the other (step 5).
5. The four PVCs restored from the members and the single snapshots (step 6).
6. The VM `vgs-check`, which mounts the four PVCs and reads the counter on each (step 6).

## Terms used in this page

- **Volume group snapshot**: a point-in-time copy of several PVCs taken in one request. Red Hat documents that it "represents copies from multiple volumes that are taken at the same point-in-time" ([OpenShift 5.0 storage](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#persistent-storage-csi-group-snapshots)). <!-- ev: group-definition -->
- **VolumeGroupSnapshotClass**: a cluster object that names the storage driver and its settings for group snapshots.
- **Member snapshot**: the ordinary `VolumeSnapshot` that a group snapshot creates for each PVC it selects.
- **Crash-consistent**: a copy that holds the disk as it would be after a power cut. The guest does not flush or pause writes first.
- **OpenShift Data Foundation (ODF)**: the Red Hat storage add-on. It provides Ceph RBD (block) and CephFS (file) storage classes.

## Before you begin

You need:

- `oc` logged in as a cluster administrator to a three-node OpenShift 5.0 cluster with OpenShift Data Foundation 4.22 and OpenShift Virtualization 5.0 installed. The nodes meet ODF's sizing for a compact cluster. The guide [Deploy multi-zone OpenShift on IBM Cloud VPC](https://www.commsology.com/guides/vpc-unmanaged-ocp/docs/guides/deploy-multi-zone-openshift-on-ibm-cloud-vpc/) builds one when you set `control_node_type = "vsi"`.
- `virtctl` 1.9 or later, `envsubst`, `ssh` and `ssh-keygen` on your workstation.
- A node that can pull `quay.io/containerdisks/fedora`.

The VM keeps its root disk in a container disk, so the tutorial needs no default storage class. Run the commands from `tutorials/group-snapshots`. Download the files for this tutorial from this page: [openshift-v5-group-snapshots.tar.gz](../../openshift-v5-group-snapshots.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Find the driver that supports group snapshots

Group snapshots need a `VolumeGroupSnapshotClass` and a snapshot sidecar in the driver's controller pod that handles group requests. List what ODF installed.

```sh
oc get csv -n openshift-storage -o custom-columns=NAME:.metadata.name,PHASE:.status.phase | grep -E 'odf-operator|ocs-operator|external-snapshotter'
oc get volumegroupsnapshotclass.groupsnapshot.storage.openshift.io
oc get volumegroupsnapshotclass.groupsnapshot.storage.k8s.io
oc get volumesnapshotclass
oc get deploy -n openshift-storage -o custom-columns=NAME:.metadata.name,SIDECARS:'.spec.template.spec.containers[*].name' | grep ctrlplugin
```

```text
ocs-operator.v4.22.7-rhodf                        Succeeded
odf-external-snapshotter-operator.v4.22.7-rhodf   Succeeded
odf-operator.v4.22.7-rhodf                        Succeeded
NAME                                       DRIVER                                  DELETIONPOLICY   AGE
ocs-storagecluster-cephfs-groupsnapclass   openshift-storage.cephfs.csi.ceph.com   Delete           40m
No resources found
NAME                                        DRIVER                                  DELETIONPOLICY   AGE
ocs-storagecluster-cephfsplugin-snapclass   openshift-storage.cephfs.csi.ceph.com   Delete           40m
ocs-storagecluster-rbdplugin-snapclass      openshift-storage.rbd.csi.ceph.com      Delete           40m
openshift-storage.cephfs.csi.ceph.com-ctrlplugin                 csi-cephfsplugin,csi-provisioner,csi-resizer,csi-attacher,csi-snapshotter,ex-csi-snapshotter,csi-addons,csi-omap-generator,log-rotator
openshift-storage.rbd.csi.ceph.com-ctrlplugin                    csi-rbdplugin,csi-provisioner,csi-resizer,csi-attacher,csi-snapshotter,csi-addons,csi-omap-generator,log-rotator
```

Look at the output. ODF created one group snapshot class, `ocs-storagecluster-cephfs-groupsnapclass`, and it uses the API group `groupsnapshot.storage.openshift.io`. The upstream Kubernetes group `groupsnapshot.storage.k8s.io` holds no class. The CephFS controller pod has a second snapshot sidecar, `ex-csi-snapshotter`. The RBD controller pod does not. So on this cluster the group snapshot path that ODF ships is CephFS. The tutorial uses CephFS volumes for the VM data disks. [Limits on RBD](#limits-on-rbd) says what happened with RBD.

<!-- ev: odf-group-class -->
<!-- ev: cephfs-ex-sidecar -->

## Step 2: Create a VM with two data disks

The VM boots from a Fedora container disk. It has two blank 2 GiB data disks, `data1` and `data2`, on the `ocs-storagecluster-cephfs` storage class. Both data volumes carry the label `vgs-group=vgs-vm`, which the group snapshot uses to select them. Cloud-init writes a script, `writer.sh`, to the guest. The script writes a rising counter to `data1` and then the same counter to `data2`, in a loop, straight to the disks. A copy of the two disks taken at one moment shows the same counter on both, or `data1` one step ahead.

Create an SSH key, load it into the manifest and apply. `envsubst` is limited to the one variable, so the `$` signs inside the script stay as they are.

```sh
ssh-keygen -t ed25519 -N '' -f ~/.ssh/vgs-demo
export SSH_PUB_KEY="$(cat ~/.ssh/vgs-demo.pub)"
envsubst '${SSH_PUB_KEY}' < 01-vm.yaml | oc apply -f -
oc wait vm/vgs-vm -n vgs-demo --for=condition=Ready --timeout=10m
oc get pvc -n vgs-demo -L vgs-group
vmssh() { virtctl ssh -n vgs-demo -i ~/.ssh/vgs-demo -l fedora -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$1" "vm/${2:-vgs-vm}"; }
until vmssh 'ls -l /dev/disk/by-id | grep virtio-data' 2>/dev/null; do sleep 10; done
```

```text
namespace/vgs-demo created
datavolume.cdi.kubevirt.io/data1 created
datavolume.cdi.kubevirt.io/data2 created
virtualmachine.kubevirt.io/vgs-vm created
virtualmachine.kubevirt.io/vgs-vm condition met
NAME    STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS                VOLUMEATTRIBUTESCLASS   AGE   VGS-GROUP
data1   Bound    pvc-a26952f3-a316-4d0e-9479-eb24163fd743   3Gi        RWX            ocs-storagecluster-cephfs   <unset>                 26s   vgs-vm
data2   Bound    pvc-5f560ec7-47e4-4498-a65f-bbcc91522011   3Gi        RWX            ocs-storagecluster-cephfs   <unset>                 26s   vgs-vm
lrwxrwxrwx. 1 root root 9 Nov 14 12:46 virtio-data1 -> ../../vdb
lrwxrwxrwx. 1 root root 9 Nov 14 12:46 virtio-data2 -> ../../vdc
```

Look at the PVC list. The `VGS-GROUP` column shows `vgs-vm` on both PVCs: the data volume labels were copied to the PVCs. The PVCs are 3 GiB although the volumes asked for 2 GiB; CDI adds room for the file system. The guest sees the two disks as `vdb` and `vdc`, with stable names under `/dev/disk/by-id`.

<!-- ev: label-propagates -->

## Step 3: Start the writer

Start the script as a service in the guest and read the first sector of each disk. Each sector holds the last counter written to that disk.

```sh
vmssh 'sudo systemd-run --unit=writer /usr/local/bin/writer.sh; sleep 5; for d in data1 data2; do printf "%s " $d; sudo dd if=/dev/disk/by-id/virtio-$d bs=512 count=1 status=none iflag=direct | tr -d "\0"; echo; done'
```

```text
Running as unit: writer.service; invocation ID: fda547ff2982460f89aa3f3764ef85e6
data1 000000000299
data2 000000000300
```

Look at the two counters. The two reads happen one after the other while the writer runs, so the values differ by a step or two.

## Step 4: Take the group snapshot while the writer runs

Apply a `VolumeGroupSnapshot` that selects the PVCs by the label from step 2, wait for it, and list the snapshots it made.

```sh
oc apply -f 02-groupsnapshot.yaml
oc wait volumegroupsnapshot.groupsnapshot.storage.openshift.io/vgs-vm-group -n vgs-demo --for=jsonpath='{.status.readyToUse}'=true --timeout=5m
oc get volumegroupsnapshot.groupsnapshot.storage.openshift.io vgs-vm-group -n vgs-demo
oc get volumesnapshot -n vgs-demo -o custom-columns=NAME:.metadata.name,PVC:.spec.source.persistentVolumeClaimName,GROUP:.status.volumeGroupSnapshotName,READY:.status.readyToUse
```

```text
volumegroupsnapshot.groupsnapshot.storage.openshift.io/vgs-vm-group created
volumegroupsnapshot.groupsnapshot.storage.openshift.io/vgs-vm-group condition met
NAME           READYTOUSE   VOLUMEGROUPSNAPSHOTCLASS                   VOLUMEGROUPSNAPSHOTCONTENT                              CREATIONTIME   AGE
vgs-vm-group   true         ocs-storagecluster-cephfs-groupsnapclass   groupsnapcontent-8856f648-e945-456a-ab17-2fcc11b4368a   6s             6s
NAME                                                                        PVC     GROUP          READY
snapshot-21e439a3ef325767c047909db74bec8abc920ec571ba8cdd26a9186e551372f5   data1   vgs-vm-group   false
snapshot-da6c8ff579b4bd2c6d07210689c3773034153d9338b08ffe1857a5cf9079e4e3   data2   vgs-vm-group   true
```

Look at the output. The group was ready 6 seconds after it was created. It made one member snapshot for each PVC, named with a hash, and each member names its group in `status.volumeGroupSnapshotName`. One member showed `READY` as `false` at the instant of the listing (`data1` or `data2`); both were `true` a minute later. The member snapshots also carried the message `Failed to set default snapshot class with error cannot find default snapshot class` in `status.error` while `readyToUse` was `true`: the cluster has no default snapshot class and the message did not stop the snapshot.

<!-- ev: group-snapshot-ready -->
<!-- ev: member-error-message -->

## Step 5: Take two single snapshots for comparison

Take a snapshot of `data1`, wait for it, then take a snapshot of `data2`. Then stop the writer and read the live counters.

```sh
oc apply -f 03-single-data1.yaml
oc wait volumesnapshot/single-data1 -n vgs-demo --for=jsonpath='{.status.readyToUse}'=true --timeout=5m
oc apply -f 04-single-data2.yaml
oc wait volumesnapshot/single-data2 -n vgs-demo --for=jsonpath='{.status.readyToUse}'=true --timeout=5m
vmssh 'sudo systemctl stop writer; for d in data1 data2; do printf "live %s " $d; sudo dd if=/dev/disk/by-id/virtio-$d bs=512 count=1 status=none iflag=direct | tr -d "\0"; echo; done'
```

```text
volumesnapshot.snapshot.storage.k8s.io/single-data1 created
volumesnapshot.snapshot.storage.k8s.io/single-data1 condition met
volumesnapshot.snapshot.storage.k8s.io/single-data2 created
volumesnapshot.snapshot.storage.k8s.io/single-data2 condition met
live data1 000000000973
live data2 000000000973
```

Look at the live counters. The writer had reached 973 on both disks when it stopped. Both groups of snapshots were taken before that, while the counter was still rising.

## Step 6: Restore the snapshots and compare

Read the names of the two member snapshots of the group, then create four PVCs: two from the group members and two from the single snapshots. The same manifest starts a second VM, `vgs-check`, with all four as disks. The VM does not run the writer, so it only reads the disks.

```sh
export GROUP_SNAP_DATA1=$(oc get volumesnapshot -n vgs-demo -o jsonpath='{range .items[?(@.status.volumeGroupSnapshotName=="vgs-vm-group")]}{.metadata.name}{" "}{.spec.source.persistentVolumeClaimName}{"\n"}{end}' | awk '$2=="data1"{print $1}')
export GROUP_SNAP_DATA2=$(oc get volumesnapshot -n vgs-demo -o jsonpath='{range .items[?(@.status.volumeGroupSnapshotName=="vgs-vm-group")]}{.metadata.name}{" "}{.spec.source.persistentVolumeClaimName}{"\n"}{end}' | awk '$2=="data2"{print $1}')
envsubst '${GROUP_SNAP_DATA1} ${GROUP_SNAP_DATA2} ${SSH_PUB_KEY}' < 05-restore.yaml | oc apply -f -
oc wait vm/vgs-check -n vgs-demo --for=condition=Ready --timeout=10m
until vmssh 'ls /dev/disk/by-id | grep -q virtio-single-data2' vgs-check 2>/dev/null; do sleep 10; done
vmssh 'for d in group-data1 group-data2 single-data1 single-data2; do printf "%s " $d; sudo dd if=/dev/disk/by-id/virtio-$d bs=512 count=1 status=none | tr -d "\0"; echo; done' vgs-check
```

```text
persistentvolumeclaim/group-data1 created
persistentvolumeclaim/group-data2 created
persistentvolumeclaim/single-data1 created
persistentvolumeclaim/single-data2 created
virtualmachine.kubevirt.io/vgs-check created
virtualmachine.kubevirt.io/vgs-check condition met
group-data1 000000000356
group-data2 000000000356
single-data1 000000000810
single-data2 000000000868
```

Look at the last four lines. The two disks restored from the group both hold 356: they are one moment of the VM. The two disks restored from single snapshots hold 810 and 868: the second snapshot saw 58 more writes than the first, because the writer ran between the two snapshot requests. A VM started from the single-snapshot pair would have two disks that were never in that state together.

Red Hat documents that a group snapshot gives "no guarantees of application consistency, for example, crash consistency, are provided beyond those provided by the storage system" ([limitations](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#persistent-storage-csi-group-snapshots-limitations_persistent-storage-csi-group-snapshots)). The writer here does not flush or pause. The group is a point-in-time copy, not an application-consistent one.

<!-- ev: group-limits -->
<!-- ev: group-consistent -->
<!-- ev: single-skew -->
<!-- ev: restore-from-members -->

## Limits on RBD

The VM disks on the `ocs-storagecluster-ceph-rbd-virtualization` storage class could not use a group snapshot on this cluster. A `VolumeGroupSnapshot` for two RBD block PVCs stayed at `readyToUse: false` with a bound content object; its only event was `CreatingGroupSnapshot`, and it was still false 13 minutes later. The RBD controller pod has no group snapshot sidecar (step 1). Setting `spec.snapshotPolicy: volumeGroupSnapshot` on the RBD `Driver` object added the feature gate `CSIVolumeGroupSnapshot=true` to the existing `csi-snapshotter` sidecar, and the group still did not become ready. The sidecar's client reads the API version `v1beta2` of the group snapshot objects, and the `groupsnapshot.storage.k8s.io` CRDs on OpenShift 5.0.1 serve only `v1`. Red Hat's release notes list group snapshots as generally available and ODF as supporting them ([OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes)).

<!-- ev: odf-supported-claim -->
<!-- ev: rbd-group-stuck -->
<!-- ev: rbd-sidecar-version -->

## Clean-up

Delete the namespace, which removes the VMs, the volumes, the snapshots and the group snapshot, and remove the SSH key.

```sh
oc delete namespace vgs-demo --wait=true
rm -f ~/.ssh/vgs-demo ~/.ssh/vgs-demo.pub
unset SSH_PUB_KEY GROUP_SNAP_DATA1 GROUP_SNAP_DATA2
unset -f vmssh
oc get pv | grep vgs-demo
oc get volumesnapshotcontent
```

```text
namespace "vgs-demo" deleted
No resources found
```

Look at the output. The namespace was gone and no `vgs-demo` volume or snapshot content was left. Right after the delete, `oc get pv` can list a volume as `Terminating` for a few seconds. Run the check again and it is gone.

<!-- ev: cleanup-group -->

## Next steps

- Read the [Red Hat documentation for CSI volume group snapshots](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#persistent-storage-csi-group-snapshots) for the restore procedure and the limits.
- To protect a VM with its own snapshot object, which quiesces the guest through the guest agent, see [VM file restore](../vm-file-restore/README.md).

## Where these come from

- [OpenShift 5.0 storage: CSI volume group snapshots](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#persistent-storage-csi-group-snapshots)
- [OpenShift 5.0 storage: limitations of volume group snapshots](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#persistent-storage-csi-group-snapshots-limitations_persistent-storage-csi-group-snapshots)
- [OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes)
- [Deploy multi-zone OpenShift on IBM Cloud VPC](https://www.commsology.com/guides/vpc-unmanaged-ocp/docs/guides/deploy-multi-zone-openshift-on-ibm-cloud-vpc/)
