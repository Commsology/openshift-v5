# Add disks to LVM Storage with dynamic device discovery

<!-- evidence: executed where=sno-v5b date=2026-11-14 -->

Switch an LVMCluster to dynamic device discovery in LVM Storage 5.0 and watch a node's volume group take in a disk that appeared after the group existed.

Time: 30 minutes

By the end of this tutorial you will have:

- the discovery policy and the disks that LVM Storage claimed on a node, read from the LVMCluster and from the node;
- a block device added to the node while the policy is `Static`, which the volume group ignores;
- the policy switched to `Dynamic`, with the volume group taking in the new device within one scan;
- a node returned to `Static` with the device removed by hand.

![Node 2, a bare metal node, runs the vg-manager pod in the namespace openshift-storage. The LVMCluster lvmcluster-sample sets the discovery policy, first Static and then Dynamic. On the node, four NVMe disks were claimed into the volume group vg1 when it was created and the boot disk nvme4n1 is excluded. A new 20 GiB sparse file, disk.img, backs the loop device /dev/loop0, which Dynamic discovery adds to vg1.](images/lvm-device-discovery.drawio.svg)

[Download the diagram](images/lvm-device-discovery.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The `LVMCluster` `lvmcluster-sample`, whose policy you change from `Static` to `Dynamic` and back (steps 2 and 3 and clean-up).
2. A 20 GiB sparse file, `disk.img`, on the node (step 2).
3. The loop device `/dev/loop0`, which stands in for a new disk. The volume group ignores it under `Static` and takes it in under `Dynamic` (steps 2 and 3).

## Terms used in this page

- **LVMCluster**: the custom resource that tells LVM Storage which volume groups to build on which nodes. This page uses one named `lvmcluster-sample`.
- **Volume group (VG)**: an LVM pool made from one or more disks. LVM Storage builds a thin pool in it and serves volumes from the pool. The device class `vg1` makes the volume group `vg1` on each node.
- **vg-manager**: the LVM Storage pod that runs on each node, builds the volume group there and reports the disks it uses.
- **Device discovery policy**: the `deviceDiscoveryPolicy` field of a device class. `Static` takes the disks found when the volume group is created and ignores later disks. `Dynamic` scans again every 30 seconds and adds new disks. [Static and dynamic device discovery in LVM Storage](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#static-and-dynamic-device-discovery-in-lvms_logical-volume-manager-storage)
- **Loop device**: a block device that the kernel backs with an ordinary file. The tutorial uses one as a new disk.

## Before you begin

You need:

- `oc` logged in to a cluster administrator account on a cluster with LVM Storage 5.0, and `jq` on your workstation.
- An LVMCluster with one device class that has no `deviceSelector` paths and the policy `Static`. The tutorial uses `lvmcluster-sample` with the device class `vg1`.
- A node whose volume group holds no data. Step 3 adds a device to the volume group, and the clean-up step removes it by hand, which is safe only for a device that holds no data.

The tutorial runs on node 2, the second node of a two-node cluster. A bare metal node cannot take a new physical disk during the tutorial, so a 20 GiB loop device stands in for one. The volume group treats it as any other block device.

Set the variables. `<path to the kubeconfig file>` is your kubeconfig file. `<NODE_NAME>` is the name of the node in `oc get nodes`.

```sh
export KUBECONFIG=<path to the kubeconfig file>
export NODE=<NODE_NAME>
```

## Step 1: Read the policy and the disks LVM Storage claimed

Read the operator version, the policy, the time the node joined and the time its volume group status was created. Then read the disks the LVMCluster reports for the node, and the physical volumes on the node.

```sh
oc get csv -n openshift-storage -o custom-columns=NAME:.metadata.name,PHASE:.status.phase
oc get lvmcluster -n openshift-storage -o custom-columns=NAME:.metadata.name,POLICY:.spec.storage.deviceClasses[0].deviceDiscoveryPolicy,STATE:.status.state
oc get node $NODE -o jsonpath='node created: {.metadata.creationTimestamp}{"\n"}'
oc get lvmvolumegroupnodestatus $NODE -n openshift-storage -o jsonpath='node status created: {.metadata.creationTimestamp}{"\n"}'
oc get lvmcluster -n openshift-storage -o json | jq -r --arg n "$NODE" '.items[0].status.deviceClassStatuses[0].nodeStatus[]|select(.node==$n)|"policy: \(.deviceDiscoveryPolicy)\nstatus: \(.status)\nin the volume group: \(.devices|join(" "))\nexcluded: \([.excluded[].name]|join(" "))"'
oc debug node/$NODE -q -- chroot /host sh -c 'pvs; vgs; lvs'
```

```text
NAME                   PHASE
lvms-operator.v5.0.0   Succeeded
NAME                POLICY   STATE
lvmcluster-sample   Static   Ready
node created: 2026-11-14T08:25:30Z
node status created: 2026-11-14T08:43:12Z
policy: RuntimeStatic
status: Ready
in the volume group: /dev/nvme0n1 /dev/nvme1n1 /dev/nvme2n1 /dev/nvme3n1
excluded: /dev/nvme4n1 /dev/nvme4n1p1 /dev/nvme4n1p2 /dev/nvme4n1p3 /dev/nvme4n1p4
  PV           VG  Fmt  Attr PSize  PFree
  /dev/nvme0n1 vg1 lvm2 a--  <6.99t    0 
  /dev/nvme1n1 vg1 lvm2 a--  <6.99t    0 
  /dev/nvme2n1 vg1 lvm2 a--  <6.99t 2.75t
  /dev/nvme3n1 vg1 lvm2 a--  <6.99t    0 
  VG  #PV #LV #SN Attr   VSize   VFree
  vg1   4   1   0 wz--n- <27.95t 2.75t
  LV          VG  Attr       LSize   Pool Origin Data%  Meta%  Move Log Cpy%Sync Convert
```

Look at the output. The policy is `Static`, and the LVMCluster reports `RuntimeStatic` for the node. The volume group status was created about 18 minutes after the node joined. At that moment vg-manager ran on the node for the first time and built the volume group `vg1` from four of the node's five NVMe disks. The fifth disk, `nvme4n1`, is the boot disk, and the status excludes it with its partitions. Red Hat's guide says that static discovery takes every available disk on the first reconcile and locks the set afterwards: "This strict filtering behavior does not apply during the very first reconciliation cycle. During this initial pass, the Operator discovers all available devices to successfully create the volume group."
<!-- ev: join-claimed -->
<!-- ev: policy-doc -->

## Step 2: Add a block device while the policy is Static

Create a 20 GiB sparse file on the node and attach it as a loop device. Wait 90 seconds, which is three times the 30-second scan period of dynamic discovery, then read the disks the LVMCluster reports and the physical volumes.

```sh
oc debug node/$NODE -q -- chroot /host sh -c 'mkdir -p /var/lib/lvms-demo && truncate -s 20G /var/lib/lvms-demo/disk.img && losetup --find --show /var/lib/lvms-demo/disk.img; lsblk -d -o NAME,SIZE,TYPE | grep loop'
sleep 90
oc get lvmcluster -n openshift-storage -o json | jq -r --arg n "$NODE" '.items[0].status.deviceClassStatuses[0].nodeStatus[]|select(.node==$n)|"policy: \(.deviceDiscoveryPolicy)\nin the volume group: \(.devices|join(" "))"'
oc debug node/$NODE -q -- chroot /host sh -c 'pvs; vgs'
```

```text
$ oc get lvmcluster -n openshift-storage -o json | jq -r --arg n "$NODE" '.items[0].status.deviceClassStatuses[0].nodeStatus[]|select(.node==$n)|"policy: \(.deviceDiscoveryPolicy)\nin the volume group: \(.devices|join(" "))"'
policy: RuntimeStatic
  PV           VG  Fmt  Attr PSize  PFree
  /dev/nvme0n1 vg1 lvm2 a--  <6.99t    0 
  /dev/nvme2n1 vg1 lvm2 a--  <6.99t 2.75t
  /dev/nvme3n1 vg1 lvm2 a--  <6.99t    0 
  VG  #PV #LV #SN Attr   VSize   VFree
  vg1   4   1   0 wz--n- <27.95t 2.75t
$ oc patch lvmcluster lvmcluster-sample -n openshift-storage --type=json -p '[{"op":"replace","path":"/spec/storage/deviceClasses/0/deviceDiscoveryPolicy","value":"Dynamic"}]'
Warning: no default deviceClass was specified, it will be mandatory to specify the generated storage class in any PVC explicitly or you will have to declare another default StorageClass
Warning: no device path(s) under deviceSelector.paths was specified for the vg1 deviceClass, device discovery will be based on the deviceDiscoveryPolicy (defaults to Static). This is not recommended for production environments. Please refer to the limitations outlined in the product documentation for further details.
```

Look at the output. The node has the loop device `loop0`, and the volume group still has four physical volumes and a size of 27.95 TiB. Static discovery ignored the new device.
<!-- ev: static-ignores -->

## Step 3: Switch to Dynamic and watch the device join

Change the policy of the device class to `Dynamic`. The patch changes one field. LVM Storage prints two warnings about the device class; they do not stop the change. Wait 45 seconds, then read the LVMCluster, the physical volumes and the vg-manager log lines that report the discovery.

```sh
oc patch lvmcluster lvmcluster-sample -n openshift-storage --type=json -p '[{"op":"replace","path":"/spec/storage/deviceClasses/0/deviceDiscoveryPolicy","value":"Dynamic"}]'
sleep 45
oc get lvmcluster -n openshift-storage -o json | jq -r --arg n "$NODE" '.items[0].status.deviceClassStatuses[0].nodeStatus[]|select(.node==$n)|"policy: \(.deviceDiscoveryPolicy)\nin the volume group: \(.devices|join(" "))"'
oc debug node/$NODE -q -- chroot /host sh -c 'pvs; vgs; lvs'
oc logs -n openshift-storage $(oc get pods -n openshift-storage -l app.kubernetes.io/name=vg-manager --field-selector spec.nodeName=$NODE -o name) --since=10m | jq -R -r 'fromjson? | select(.msg|test("new available|extending|extended")) | "\(.ts) \(.msg)"'
```

```text
$ sleep 45
$ oc get lvmcluster -n openshift-storage -o json | jq -r --arg n "$NODE" '.items[0].status.deviceClassStatuses[0].nodeStatus[]|select(.node==$n)|"policy: \(.deviceDiscoveryPolicy)\nin the volume group: \(.devices|join(" "))"'
policy: RuntimeDynamic
$ oc debug node/$NODE -q -- chroot /host sh -c 'pvs; vgs; lvs'
  PV           VG  Fmt  Attr PSize   PFree  
  /dev/nvme0n1 vg1 lvm2 a--   <6.99t      0 
  /dev/nvme1n1 vg1 lvm2 a--   <6.99t      0 
  /dev/nvme2n1 vg1 lvm2 a--   <6.99t   2.75t
  /dev/nvme3n1 vg1 lvm2 a--   <6.99t      0 
  VG  #PV #LV #SN Attr   VSize  VFree
  vg1   5   1   0 wz--n- 27.96t 2.77t
  LV          VG  Attr       LSize   Pool Origin Data%  Meta%  Move Log Cpy%Sync Convert
  thin-pool-1 vg1 twi-a-tz-- <25.17t             0.00   0.53                            
2026-11-14T09:37:14Z new available devices were discovered and status was updated to progressing
2026-11-14T09:37:14Z new available devices discovered
2026-11-14T09:37:14Z extending an existing volume group
```

Look at the output. The policy reads `RuntimeDynamic`, and `/dev/loop0` is in the volume group. `pvs` lists five physical volumes and `vgs` shows 27.96 TiB and 2.77 TiB free. The vg-manager log reports `new available devices discovered` and `extending an existing volume group` in the same second. The patch was applied about 45 seconds before the read, and the device joined within one 30-second scan.
<!-- ev: dynamic-adds -->

Red Hat warns that dynamic discovery adds any new block device, and that a device in a volume group cannot be removed afterwards by LVM Storage: "After a device is added to the VG, you cannot remove the device." The next section removes the loop device by hand.
<!-- ev: removal-doc -->

## Clean-up

Set the policy back to `Static` first, so that dynamic discovery does not add the loop device again. Remove the empty loop device from the volume group, detach it and delete its file. The status of the LVMCluster still lists the removed device, so restart the vg-manager pod on the node and read the status again.

```sh
oc patch lvmcluster lvmcluster-sample -n openshift-storage --type=json -p '[{"op":"replace","path":"/spec/storage/deviceClasses/0/deviceDiscoveryPolicy","value":"Static"}]'
sleep 40
oc debug node/$NODE -q -- chroot /host sh -c 'vgreduce vg1 /dev/loop0 && pvremove /dev/loop0 && losetup -d /dev/loop0 && rm -rf /var/lib/lvms-demo; pvs; losetup -a'
oc get lvmvolumegroupnodestatus $NODE -n openshift-storage -o jsonpath='{.spec.nodeStatus[0].devices}{"\n"}'
oc delete -n openshift-storage $(oc get pods -n openshift-storage -l app.kubernetes.io/name=vg-manager --field-selector spec.nodeName=$NODE -o name)
sleep 20
oc wait pod -n openshift-storage -l app.kubernetes.io/name=vg-manager --for=condition=Ready --timeout=3m
sleep 30
oc get lvmvolumegroupnodestatus $NODE -n openshift-storage -o jsonpath='{.spec.nodeStatus[0].devices}{"\n"}'
oc get lvmcluster -n openshift-storage -o custom-columns=NAME:.metadata.name,POLICY:.spec.storage.deviceClasses[0].deviceDiscoveryPolicy,STATE:.status.state
oc debug node/$NODE -q -- chroot /host sh -c 'pvs; vgs; lvs; losetup -a; ls /var/lib/lvms-demo 2>&1 || echo "no lvms-demo folder"'
unset NODE
```

```text
Warning: no default deviceClass was specified, it will be mandatory to specify the generated storage class in any PVC explicitly or you will have to declare another default StorageClass
Warning: no device path(s) under deviceSelector.paths was specified for the vg1 deviceClass, device discovery will be based on the deviceDiscoveryPolicy (defaults to Static). This is not recommended for production environments. Please refer to the limitations outlined in the product documentation for further details.
lvmcluster.lvm.topolvm.io/lvmcluster-sample patched
  Removed "/dev/loop0" from volume group "vg1"
  Labels on physical volume "/dev/loop0" successfully wiped.
  PV           VG  Fmt  Attr PSize  PFree
  /dev/nvme0n1 vg1 lvm2 a--  <6.99t    0 
  /dev/nvme1n1 vg1 lvm2 a--  <6.99t    0 
  /dev/nvme2n1 vg1 lvm2 a--  <6.99t 2.75t
  /dev/nvme3n1 vg1 lvm2 a--  <6.99t    0 
["/dev/loop0","/dev/nvme0n1","/dev/nvme1n1","/dev/nvme2n1","/dev/nvme3n1"]
pod "vg-manager-x757s" deleted from openshift-storage namespace
pod/vg-manager-7nbbj condition met
pod/vg-manager-k7vj6 condition met
["/dev/nvme0n1","/dev/nvme1n1","/dev/nvme2n1","/dev/nvme3n1"]
NAME                POLICY   STATE
lvmcluster-sample   Static   Ready
  PV           VG  Fmt  Attr PSize  PFree
  /dev/nvme0n1 vg1 lvm2 a--  <6.99t    0 
  /dev/nvme1n1 vg1 lvm2 a--  <6.99t    0 
  /dev/nvme2n1 vg1 lvm2 a--  <6.99t 2.75t
  /dev/nvme3n1 vg1 lvm2 a--  <6.99t    0 
  VG  #PV #LV #SN Attr   VSize   VFree
  vg1   4   1   0 wz--n- <27.95t 2.75t
  LV          VG  Attr       LSize   Pool Origin Data%  Meta%  Move Log Cpy%Sync Convert
  thin-pool-1 vg1 twi-a-tz-- <25.17t             0.00   0.53                            
ls: cannot access '/var/lib/lvms-demo': No such file or directory
no lvms-demo folder
```

Look at the output. After the manual removal the node status still listed `/dev/loop0`. After the vg-manager pod restarted, it lists the four NVMe disks, the policy is `Static` and the volume group has four physical volumes. The thin pool keeps the size it has. If the pool grew while dynamic discovery was on, it stays larger, because LVM cannot shrink a thin pool.
<!-- ev: cleanup -->

## Next steps

- Read Red Hat's guide to [static and dynamic device discovery](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#static-and-dynamic-device-discovery-in-lvms_logical-volume-manager-storage). It describes explicit `deviceSelector` paths as the fully deterministic configuration, and ignores the policy when paths are set.
- Set the policy at creation time. A new LVMCluster without `deviceSelector` paths gets `Static`, and an LVMCluster created before the field existed behaves as `Dynamic`.

## Where these come from

- [Static and dynamic device discovery in LVM Storage (OpenShift 5.0)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#static-and-dynamic-device-discovery-in-lvms_logical-volume-manager-storage)
