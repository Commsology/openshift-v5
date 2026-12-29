# Check five small OpenShift 5.0 platform changes

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Check five small OpenShift 5.0 changes on a cluster: scratch space, detached disks, the Operator Update Planner, the etcd size limit and boot loader updates.

Time: 60 minutes

By the end of this tutorial you will have:

- the storage class that CDI chose for the scratch space of a disk import, and the same import with the `HyperConverged` override;
- the result of deleting a VM that owned a disk detached from it;
- the Operator Update Planner columns on the Installed Operators page;
- the etcd database quota and size, and a quota change tested without applying it;
- the state of the boot loader update service on a node;
- a clean-up that undoes the two changes the page makes.

![Inside your cluster, the namespace small-demo holds the DataVolume scratch-default with a scratch PVC on ibmc-vpc-file-vm, the DataVolume scratch-override with a scratch PVC on lvms-vg1, and the stopped VM owner-vm with the DataVolume keep-disk. The HyperConverged setting scratchSpaceStorageClass points to the lvms-vg1 scratch PVC. Below the namespace, you read the etcd quota, the console Installed Operators page and the bootloader-update.service of a node, and change none of them.](images/small-5-0-changes.drawio.svg)

[Download the diagram](images/small-5-0-changes.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed on this page; grey labels are already there.

1. The scratch space checks: two imports, the second with the `HyperConverged` override `scratchSpaceStorageClass` set to `lvms-vg1` and then removed.
2. The detached disk check: a stopped VM `owner-vm` that owns the DataVolume `keep-disk`.
3. The read-only checks: you read the Operator Update Planner columns in the console, the etcd database quota and the boot loader update service of a node, and change nothing (steps 5 to 7).

## Terms used in this page

- **CDI**: Containerized Data Importer. The OpenShift Virtualization component that imports disk images into persistent volume claims.
- **Scratch space**: a temporary persistent volume claim (PVC) that CDI creates during some imports and deletes when the import ends. A registry import uses it to unpack the image layers.
- **DataVolume**: a CDI resource that asks for a PVC and fills it from a source such as a container registry.
- **Owner reference**: a field on a Kubernetes object that names the object it belongs to. When the owner is deleted, garbage collection deletes the objects that still name it as owner.
- **Operator Update Planner**: a part of the web console that shows lifecycle and compatibility information for installed Operators.
- **etcd backend quota**: the largest size the etcd database may reach before etcd refuses writes.
- **bootupd**: the RHCOS tool that updates the boot loader. Its command is `bootupctl`.

## Before you begin

You need:

- `oc` logged in to the cluster as a cluster administrator. Set `KUBECONFIG` to the path of your kubeconfig file.
- A cluster on OpenShift 5.0 with OpenShift Virtualization 5.0 and a second storage class that is not the default. The commands use `ibmc-vpc-file-vm` as that class and `lvms-vg1` as the default.
- Access to the web console for Step 5.
- Access to `quay.io` from the cluster, because the import in Steps 2 and 3 pulls the image `quay.io/containerdisks/fedora:latest`.

The page changes one cluster-wide setting: Step 3 sets `spec.storage.scratchSpaceStorageClass` on the `HyperConverged` resource, and Step 3 also removes it. Everything else the page creates is in the namespace `small-demo`. The page makes no change to etcd and no change to a node, and it does not restart anything.

Run the commands from `tutorials/small-5-0-changes`. Download the files for this tutorial from this page: [openshift-v5-small-5-0-changes.tar.gz](../../openshift-v5-small-5-0-changes.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Create the namespace and check the versions

Create the namespace `small-demo`, which holds everything the page creates. Then print the OpenShift version, the storage classes and the `HyperConverged` storage settings.

```sh
oc apply -f manifests/01-namespace.yaml
oc get clusterversion version -o jsonpath='{.status.desired.version}{"\n"}'
oc get storageclass
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.storage.scratchSpaceStorageClass}{"|\n"}'
```

```text
5.0.1
NAME                 PROVISIONER           RECLAIMPOLICY   VOLUMEBINDINGMODE      ALLOWVOLUMEEXPANSION   AGE
ibmc-vpc-file-vm     vpc.file.csi.ibm.io   Delete          Immediate              true                   24h
lvms-vg1 (default)   topolvm.io            Delete          WaitForFirstConsumer   true                   2d1h
|
```

The last line is the value of `scratchSpaceStorageClass`. It is empty before Step 3 and the line shows only `|`.

## Step 2: Check that scratch space uses the class of the target volume

In OpenShift Virtualization 5.0, CDI creates the scratch space PVC from the storage class of the target volume. It no longer falls back to the cluster default class. The setting needs no feature gate. [Red Hat: OpenShift Virtualization 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-new_virt-5-0-release-notes)

Import the Fedora container disk into a DataVolume on `ibmc-vpc-file-vm`, which is not the default class. A registry import with `pullMethod: pod` needs scratch space. CDI names the scratch PVC `prime-<uid>-scratch`. The script finds it by the suffix `-scratch`, polls once a second for up to 10 minutes, prints its storage class, access mode and size, and waits for the import to finish.

```sh
oc apply -f manifests/02-import-default.yaml
./scripts/watch-scratch.sh small-demo scratch-default
```

```text
scratch persistentvolumeclaim/prime-cd989f4b-28d9-4c2d-a64c-95d2cc4fecfa-scratch: ibmc-vpc-file-vm ReadWriteOnce 11382292480
datavolume.cdi.kubevirt.io/scratch-default condition met
```

<!-- ev: scratch-target-class -->
The first line names the scratch PVC and shows `ibmc-vpc-file-vm`, the class of the target volume, and not `lvms-vg1`, the default class. The scratch PVC was `ReadWriteOnce` (RWO) and 11382292480 bytes (10855Mi). The last line is the `oc wait` message that the DataVolume `scratch-default` met its condition. <!-- ev: file-class-rounding -->
The file storage class rounds sizes up: the target PVC `scratch-default` is 11Gi for the 10Gi import. Check that CDI deleted the scratch PVC after the import. The first `oc get pvc` right after the wait can also list a `prime-<uid>` PVC on the same volume, with extra columns. CDI deletes it within about a minute, so run the command again if it appears:

```sh
oc get pvc -n small-demo
oc get cdiconfig config -o jsonpath='{.status.scratchSpaceStorageClass}{"|\n"}'
```

```text
NAME              STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS       AGE
scratch-default   Bound    pvc-7158a800-85db-418b-9760-55ee0d104c73   11Gi       RWX            ibmc-vpc-file-vm   15m
|
```

Only the PVC `scratch-default` is left, and the CDI configuration reports no calculated scratch storage class: the line shows only `|`.

## Step 3: Override the scratch space storage class

The field `spec.storage.scratchSpaceStorageClass` on the `HyperConverged` resource sets the scratch space class for every import on the cluster. [Red Hat: OpenShift Virtualization 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-new_virt-5-0-release-notes) This step sets it to `lvms-vg1`, runs a second import, and removes the field again.

```sh
oc patch hyperconverged kubevirt-hyperconverged -n openshift-cnv --type=merge -p '{"spec":{"storage":{"scratchSpaceStorageClass":"lvms-vg1"}}}'
oc wait cdiconfig/config --for=jsonpath='{.status.scratchSpaceStorageClass}'=lvms-vg1 --timeout=120s
oc apply -f manifests/03-import-override.yaml
./scripts/watch-scratch.sh small-demo scratch-override
```

```text
scratch persistentvolumeclaim/prime-c5bb8742-5784-4676-b5f2-cecb8279306d-scratch: lvms-vg1 ReadWriteOnce 11382292480
datavolume.cdi.kubevirt.io/scratch-override condition met
```

<!-- ev: scratch-override -->
The scratch PVC was `ReadWriteOnce`, 11382292480 bytes (10855Mi), on `lvms-vg1`, while its target volume stayed on `ibmc-vpc-file-vm`. <!-- ev: override-not-reverted -->
The HyperConverged operator did not revert the override within 4 minutes. Now remove the field and check that the cluster is back to its earlier state:

```sh
oc patch hyperconverged kubevirt-hyperconverged -n openshift-cnv --type=json -p '[{"op":"remove","path":"/spec/storage"}]'
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.storage.scratchSpaceStorageClass}{"|\n"}'
n=0; until [ -z "$(oc get cdiconfig config -o jsonpath='{.status.scratchSpaceStorageClass}')" ] || [ $n -ge 60 ]; do sleep 2; n=$((n+1)); done
```

```text
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
|
```

The patch removes the whole `spec.storage` object, which is correct only because `scratchSpaceStorageClass` is its only field. The second command prints the line `|`, which means the field is empty. The loop is a plain shell loop because macOS has no `timeout` command. It ends when the CDI configuration holds no calculated class, or after 60 checks 2 seconds apart (2 minutes). `oc wait` cannot wait for an empty value. The loop prints nothing.

## Step 4: Delete a VM and try to keep its detached disk

The OpenShift Virtualization 5.0 release notes list as fixed an issue where a disk detached from a VM was deleted with that VM. Before the fix, the DataVolume kept an owner reference to the original VM, and garbage collection deleted the DataVolume and its PVC with the VM. [Red Hat: OpenShift Virtualization 5.0 release notes, fixed issues](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-bug-fixes_virt-5-0-release-notes) <!-- ev: detached-disk-defect -->
On OpenShift Virtualization 5.0.0 the commands in this step did not show that fix: the DataVolume and PVC were deleted. Treat this step as a check of that defect.

Create a stopped VM named `owner-vm` that owns a 1 GiB DataVolume named `keep-disk`. The VM never starts. Print the owner reference of the DataVolume. The file storage class gives the PVC a capacity of 10Gi for the 1Gi request.

```sh
oc apply -f manifests/04-owner-vm.yaml
oc wait dv/keep-disk -n small-demo --for=jsonpath='{.status.phase}'=Succeeded --timeout=300s
oc get dv keep-disk -n small-demo -o jsonpath='{.metadata.ownerReferences[*].kind}{" "}{.metadata.ownerReferences[*].name}{"\n"}'
```

```text
virtualmachine.kubevirt.io/owner-vm created
datavolume.cdi.kubevirt.io/keep-disk condition met
VirtualMachine owner-vm
```

The owner reference names the kind `VirtualMachine` and the name `owner-vm`.

Detach the disk. The patch removes the disk, its volume and the DataVolume template from the VM. Then print the owner reference again.

```sh
oc patch vm owner-vm -n small-demo --type=json --patch-file manifests/05-detach.json
oc get dv keep-disk -n small-demo -o jsonpath='{.metadata.ownerReferences[*].kind}{"|\n"}'
```

```text
virtualmachine.kubevirt.io/owner-vm patched
VirtualMachine|
```

The owner reference was still `VirtualMachine` after the patch. With the fix, the list would be empty and the line would show only `|`. Delete the VM and look for the DataVolume and PVC:

```sh
oc delete vm owner-vm -n small-demo
oc get dv,pvc keep-disk -n small-demo
```

```text
virtualmachine.kubevirt.io "owner-vm" deleted from small-demo namespace
Error from server (NotFound): datavolumes.cdi.kubevirt.io "keep-disk" not found
Error from server (NotFound): persistentvolumeclaims "keep-disk" not found
```

Garbage collection deleted the DataVolume and the PVC with the VM. <!-- ev: detached-disk-methods -->
Three other ways of detaching the disk gave the same result:

- Mark the volume hotpluggable on a running VM, apply the same patch, then delete the VM.
- Run `virtctl addvolume keep-disk --persist` and `virtctl removevolume keep-disk --persist` on a running VM, then delete the VM.
- On a stopped VM, remove only the disk and the volume and keep the DataVolume template. The API server rejected this with `DataVolumeTemplate entry spec.dataVolumeTemplate[0] must be referenced in the VMI template's 'volumes' list`.

In the first two cases the owner reference stayed `VirtualMachine` and the delete removed the DataVolume and PVC. To keep data from a detached disk on 5.0.0, copy the disk to a PVC that no VM owns before you delete the VM.

## Step 5: Find the Operator Update Planner

The Operator Update Planner adds lifecycle and compatibility information to the Installed Operators page of the web console. It covers Operators installed with OLM Classic. When catalog metadata is available, the page shows the support phase of each Operator, the end date of that phase, and compatibility with the current OpenShift version. It is not available for hosted control planes. [Red Hat: OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-operator-lifecycle_release-notes)

List the Operators that OLM Classic installed. The planner covers these.

```sh
oc get csv -n openshift-cnv -o custom-columns=NAME:.metadata.name,PHASE:.status.phase
oc get subscription -A
```

```text
NAME                                      PHASE
cluster-observability-operator.v1.5.5     Succeeded
kubevirt-hyperconverged-operator.v5.0.0   Succeeded
NAMESPACE                                  NAME                             PACKAGE                          SOURCE             CHANNEL
openshift-cluster-observability-operator   cluster-observability-operator   cluster-observability-operator   redhat-operators   stable
openshift-cnv                              hco-operatorhub                  kubevirt-hyperconverged          redhat-operators   stable
openshift-mtv                              mtv-operator                     mtv-operator                     redhat-operators
openshift-nmstate                          kubernetes-nmstate-operator      kubernetes-nmstate-operator      redhat-operators   stable
openshift-storage                          lvms-operator                    lvms-operator                    redhat-operators
```

The Update Planner has no API that `oc` lists. The cluster has a console plugin named `cluster-update-console-plugin`, which provides the console page. In the web console, select **Operators**, then **Installed Operators**. Select the project `openshift-cnv`. The Cluster Observability Operator row shows the compatibility and the support phase. <!-- ev: update-planner-row -->
The OpenShift Virtualization 5.0.0 row shows `-` in the **Cluster compatibility** and **Support phase** columns.

![The Installed Operators page for the project openshift-cnv. The table has the columns Cluster compatibility and Support phase. Cluster Observability Operator 1.5.5 shows Compatible and Full support until Mar 31, 2030. OpenShift Virtualization 5.0.0 shows a dash in both columns.](images/installed-operators-openshift-cnv.png)

## Step 6: Read the etcd database quota

OpenShift 5.0 lets you raise the etcd backend quota from 8 GiB up to 16 GiB with `spec.backendQuotaGiB` on the `etcd` resource named `cluster`. No feature gate is needed. You cannot lower the value after you raise it. The only way back to a lower quota is to restore the cluster from an etcd backup taken before the change. Red Hat advises against using the field unless the database is near the 8 GiB limit. [Red Hat: Selectable etcd database size for large clusters](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/etcd/index#etcd-selectable-db_etcd-performance)

This step makes no change. It reads the quota and the database size, then asks the API server to check two values without storing them.

```sh
oc get etcd cluster -o jsonpath='{.spec.backendQuotaGiB}{"\n"}'
POD=$(oc -n openshift-etcd get pod -l app=etcd -o name | head -1)
oc -n openshift-etcd exec -c etcdctl "$POD" -- etcdctl endpoint status -w simple | cut -d, -f1,3,5
oc -n openshift-etcd get "$POD" -o jsonpath='{range .spec.containers[?(@.name=="etcd")].env[?(@.name=="ETCD_QUOTA_BACKEND_BYTES")]}{.value}{"\n"}{end}'
oc patch etcd cluster --type=merge -p '{"spec":{"backendQuotaGiB":12}}' --dry-run=server
oc patch etcd cluster --type=merge -p '{"spec":{"backendQuotaGiB":7}}' --dry-run=server
oc get etcd cluster -o jsonpath='{.spec.backendQuotaGiB}{"\n"}'
```

```text
8
https://10.243.0.5:2379, 3.6.13, 342 MB
8589934592
etcd.operator.openshift.io/cluster patched
The Etcd "cluster" is invalid:
* spec.backendQuotaGiB: Invalid value: 7: spec.backendQuotaGiB in body should be greater than or equal to 8
* spec.backendQuotaGiB: Invalid value: 7: etcd backendQuotaGiB may not be decreased
8
```

<!-- ev: etcd-quota -->
The field shows `8`. The next line shows the etcd endpoint, its version and its database size. The quota in the pod is `8589934592` bytes, which is 8 GiB. The dry run of `12` is accepted. The dry run of `7` is rejected with two messages: the value must be at least 8, and `etcd backendQuotaGiB may not be decreased`. The last line shows `8`, so neither dry run changed the resource.

## Step 7: Read the boot loader update service

In OpenShift 5.0, RHCOS updates the boot loader when a node moves to a new operating system image. On x86_64 and ARM nodes, `bootloader-update.service` does this. On UEFI systems it updates the boot loader in the EFI System Partition. On BIOS systems it writes the boot loader to the boot sectors. Before 5.0 you ran `bootupctl update` by hand or applied a machine config. [Red Hat: OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-rhcos_release-notes)

The update happens during an operating system update, which reboots the node. This step does not start an update, and it does not reboot or change the node. It reads the unit and the `bootupctl` state through a debug pod.

```sh
NODE=$(oc get node -o name | head -1)
oc debug "$NODE" -q -- chroot /host sh -c 'rpm -q bootupd; systemctl cat bootloader-update.service | grep -E "^(Description|ExecStart)"; systemctl is-enabled bootloader-update.service; systemctl is-active bootloader-update.service; bootupctl status'
```

```text
bootupd-0.2.35-1.el10_2.x86_64
Description=Update bootloader on boot
ExecStart=/usr/bin/bootupctl update
disabled
inactive
Available components: BIOS EFI
```

<!-- ev: bootupd-state -->
The package `bootupd` is installed. The unit is described as `Update bootloader on boot` and its `ExecStart` is `/usr/bin/bootupctl update`. On the node, the unit is `disabled` and `inactive`, and `bootupctl status` lists the components `BIOS` and `EFI`.

## Step 8: Clean up

Delete the namespace `small-demo`, which removes the DataVolumes, the PVCs and the VM. Check that the `HyperConverged` field is empty and that no PVC of the namespace is left.

```sh
oc delete namespace small-demo
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.storage.scratchSpaceStorageClass}{"|\n"}'
oc get etcd cluster -o jsonpath='{.spec.backendQuotaGiB}{"\n"}'
n=0; until ! oc get pv | grep -q small-demo || [ $n -ge 60 ]; do sleep 10; n=$((n+1)); done
oc get pv | grep small-demo
```

```text
namespace "small-demo" deleted
|
8
```

The namespace is deleted, the `HyperConverged` field line shows only `|`, and the etcd quota is `8`. The persistent volumes of the namespace stay `Released` for between 30 seconds and 5 minutes before they disappear. The loop is a plain shell loop because macOS has no `timeout` command. It checks every 10 seconds, up to 60 times (10 minutes), and the last command then prints nothing.

## Next steps

- Read [Selectable etcd database size for large clusters](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/etcd/index#etcd-selectable-db_etcd-performance) before you raise the quota on a cluster that needs it.
- Read the [OpenShift Virtualization 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes) for the other 5.0 changes.

## Where these come from

- [OpenShift Virtualization 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes)
- [OpenShift Virtualization 5.0 release notes: new features](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-new_virt-5-0-release-notes)
- [OpenShift Virtualization 5.0 release notes: fixed issues](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-bug-fixes_virt-5-0-release-notes)
- [OpenShift 5.0 release notes: Operator lifecycle](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-operator-lifecycle_release-notes)
- [OpenShift 5.0 release notes: RHCOS](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-rhcos_release-notes)
- [Selectable etcd database size for large clusters (Red Hat OpenShift 5.0 docs)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/etcd/index#etcd-selectable-db_etcd-performance)
