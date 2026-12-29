# Live migrate VMs between RHCOS 9 and 10 nodes

<!-- evidence: executed where=sno-v5b date=2026-11-14 -->

Put one node on RHEL CoreOS 9.8 and another on 10.2 in one OpenShift 5.0 cluster, then live migrate a running VM from one to the other and back.

Time: 90 minutes

By the end of this tutorial you will have:

- the OS streams that the cluster offers and the stream that each node pool uses;
- one node moved to RHCOS 9 by a machine config pool of its own with `osImageStream`;
- a running VM live migrated from the RHCOS 10 node to the RHCOS 9 node and back;
- proof that the VM kept its VMI and boot time, and a measurement of the longest gap in the guest;
- the node returned to the cluster default stream.

![A cluster with two nodes. Node 1 runs RHCOS 10.2 with kernel 6.12 and follows the OSImageStream default rhel-10. Node 2 runs RHCOS 9.8 with kernel 5.14, because the machine config pool rhel9 sets the stream rhel-9. The VM mig-vm, a Fedora 42 guest, starts on node 1, live migrates to node 2 without a restart, and migrates back.](images/vm-live-migration-rhcos.drawio.svg)

[Download the diagram](images/vm-live-migration-rhcos.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The machine config pool `rhel9` sets `osImageStream` to `rhel-9`, so node 2 moves to RHCOS 9.8 (step 2).
2. The VM `mig-vm`, a Fedora 42 guest, starts on node 1 (step 3).
3. The same VM after the live migration to node 2 (step 4) and back to node 1 (step 5). Its VMI UID and boot time do not change.

## Terms used in this page

- **RHCOS**: Red Hat Enterprise Linux CoreOS, the operating system of an OpenShift node. RHCOS 9.8 is based on RHEL 9 and RHCOS 10.2 on RHEL 10.
- **OS stream**: a named set of OS images in the release. OpenShift 5.0 offers `rhel-10` and `rhel-9`. The `OSImageStream` object named `cluster` lists them and names the default.
- **Machine config pool (MCP)**: a group of nodes that receive the same machine configuration. A pool can set `spec.osImageStream` to use a stream other than the default.
- **VMIM**: a `VirtualMachineInstanceMigration`, the object that records one live migration.
- **VMI**: a `VirtualMachineInstance`, the running copy of a VM. A restart creates a new one with a new UID.

## Before you begin

You need:

- `oc` logged in to a cluster administrator account on a cluster with OpenShift 5.0 and OpenShift Virtualization 5.0, and `virtctl`, `envsubst` and `ssh-keygen` on your workstation.
- Two worker nodes of the same CPU generation that can run VMs, and at least one of them movable to its own pool. The tutorial calls the node that moves to the RHCOS 9 pool node 2. The other node, node 1, stays on RHCOS 10.
- Pull access from the cluster to `quay.io`, for the Fedora container disk. Each node also pulls its OS image from the registry named in `status.availableStreams[].osImage` of the `OSImageStream`, so a node must reach that registry from its node address after a reboot.
- The files for this tutorial, in the folder `tutorials/vm-live-migration-rhcos`. Download them from this page as [openshift-v5-vm-live-migration-rhcos.tar.gz](../../openshift-v5-vm-live-migration-rhcos.tar.gz), unpack it, and run the commands from the folder it makes.

Red Hat's machine configuration guide says that a cluster with a mixture of RHCOS 9.x and 10.x nodes is not supported, and the tutorial runs on a standalone cluster. Red Hat's OpenShift Virtualization 5.0 release notes say that live migration between RHCOS 9.x and 10.x worker nodes is supported. The tutorial tests the migration and does not make the mixed cluster supported. [Updating the cluster to RHCOS 10.x](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/machine_configuration/index) [Virtualization release notes 5.0](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index)
<!-- ev: support-statement -->

In `manifests/02-vm.yaml`, replace the node name in the `nodeAffinity` with the name of node 1.

Step 2 reboots the node into RHCOS 9 and the clean-up step reboots it back into RHCOS 10. Each reboot takes about 10 minutes. The VM in step 3 is the only workload the tutorial creates.

Set the variables, then run every command from `tutorials/vm-live-migration-rhcos`. Replace the values in angle brackets: the first two are your own paths, and `<node name of node 2>` is the name of the node that moves to RHCOS 9.

```sh
export KUBECONFIG=<path to the kubeconfig file>
export MG_DIR=<path to your working folder>
mkdir -p "$MG_DIR"
export NODE=<node name of node 2>
```

## Step 1: Read the streams, the pools and the node OS

Read the default stream and the streams on offer, the stream each pool sets, and the OS and kernel of each node.

```sh
oc get osimagestream cluster -o jsonpath='default: {.spec.defaultStream}{"\n"}{range .status.availableStreams[*]}available: {.name}{"\n"}{end}'
oc get mcp -o custom-columns=POOL:.metadata.name,STREAM:.spec.osImageStream.name,MACHINES:.status.machineCount
oc get nodes -o custom-columns=NAME:.metadata.name,OS:.status.nodeInfo.osImage,KERNEL:.status.nodeInfo.kernelVersion
```

```text
default: rhel-10
available: rhel-10
available: rhel-9
POOL     STREAM   MACHINES
master   <none>   1
worker   <none>   1
NAME                                     OS                                                           KERNEL
sno-v5b-host1.sno-v5b.ibmcloud.private   Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)   6.12.0-211.73.1.el10_2.x86_64
sno-v5b-host2.sno-v5b.ibmcloud.private   Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)   6.12.0-211.73.1.el10_2.x86_64
```

Look at the output. The cluster default is `rhel-10` and `rhel-9` is also available. Neither pool sets a stream, so both use the default, and both nodes run RHCOS 10.2 with kernel 6.12.
<!-- ev: streams-before -->

## Step 2: Give one node its own pool on the rhel-9 stream

The manifest `manifests/01-pool.yaml` creates the pool `rhel9` with `osImageStream.name: rhel-9`. The pool takes the machine configs of the `worker` role and of its own role, and selects the nodes that carry the label `node-role.kubernetes.io/rhel9`. Labelling the node moves it into the new pool. The pool drains the node, rebases it onto the RHCOS 9 image and reboots it. The first `oc wait` waits for the update to start and the second for it to finish. The `oc get csr` line approves any kubelet serving certificate request that the reboot left pending.

```sh
oc apply -f manifests/01-pool.yaml
oc label node $NODE node-role.kubernetes.io/rhel9=
oc wait mcp/rhel9 --for=condition=Updating=True --timeout=5m
oc wait mcp/rhel9 --for=condition=Updated=True --timeout=60m
sleep 30
oc get csr | awk '/Pending/{print $1}' | xargs -r oc adm certificate approve
oc get mcp -o custom-columns=POOL:.metadata.name,STREAM:.spec.osImageStream.name,MACHINES:.status.machineCount,UPDATED:.status.updatedMachineCount
oc get nodes -o custom-columns=NAME:.metadata.name,OS:.status.nodeInfo.osImage,KERNEL:.status.nodeInfo.kernelVersion
```

```text
machineconfigpool.machineconfiguration.openshift.io/rhel9 created
node/sno-v5b-host2.sno-v5b.ibmcloud.private labeled
machineconfigpool.machineconfiguration.openshift.io/rhel9 condition met
machineconfigpool.machineconfiguration.openshift.io/rhel9 condition met
certificatesigningrequest.certificates.k8s.io/csr-rjw8f approved
POOL     STREAM   MACHINES   UPDATED
master   <none>   1          1
rhel9    rhel-9   1          1
worker   <none>   0          0
NAME                                     OS                                                           KERNEL
sno-v5b-host1.sno-v5b.ibmcloud.private   Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)   6.12.0-211.73.1.el10_2.x86_64
sno-v5b-host2.sno-v5b.ibmcloud.private   Red Hat Enterprise Linux CoreOS 9.8.20261102-0 (Plow)        5.14.0-687.65.1.el9_8.x86_64
```

Look at the output. The pool `rhel9` sets the stream `rhel-9` and has one updated machine. Node 2 reports RHCOS 9.8 with a 5.14 kernel, and node 1 still reports RHCOS 10.2 with kernel 6.12.
<!-- ev: node-on-rhel9 -->

## Step 3: Create a VM on the RHCOS 10 node

The manifest `manifests/02-vm.yaml` creates the namespace `mig-demo` and one Fedora 42 VM, `mig-vm`, with a container disk, 2 GiB of memory, and a preference for node 1. The manifest holds the host name of node 1 in its node affinity, under `kubernetes.io/hostname`. Replace it with the name of your node 1 before you apply it. At boot the guest starts a loop that appends the time to `/dev/shm/ticks` every 0.1 seconds. The file lives in the guest's memory, so a restart empties it. The command waits for the guest to accept an SSH login, shows where the VM runs and whether it can live migrate, and records the VMI UID, the guest boot time, the guest kernel and the guest OS.

```sh
ssh-keygen -q -t ed25519 -N '' -f "$MG_DIR/mig-demo"
export SSH_PUB_KEY="$(cat "$MG_DIR/mig-demo.pub")"
envsubst < manifests/02-vm.yaml | oc apply -f -
oc wait vmi/mig-vm -n mig-demo --for=condition=Ready --timeout=10m
for i in $(seq 1 30); do scripts/guest.sh mig-vm true && break; sleep 10; done
oc get vmi mig-vm -n mig-demo -o 'custom-columns=NAME:.metadata.name,NODE:.status.nodeName,LIVE-MIGRATABLE:.status.conditions[?(@.type=="LiveMigratable")].status'
export MG_UID=$(oc get vmi mig-vm -n mig-demo -o jsonpath='{.metadata.uid}')
echo "vmi: $MG_UID"
scripts/guest.sh mig-vm 'echo "boot: $(uptime -s)"; uname -r; cat /etc/redhat-release'
```

```text
namespace/mig-demo created
virtualmachine.kubevirt.io/mig-vm created
virtualmachineinstance.kubevirt.io/mig-vm condition met
NAME     NODE                                     LIVE-MIGRATABLE
mig-vm   sno-v5b-host1.sno-v5b.ibmcloud.private   True
vmi: a10b1fd5-e6d4-4ddf-a1e8-a0277c47c2d6
boot: 2026-11-14 10:51:32
6.14.0-63.fc42.x86_64
Fedora release 42 (Adams)
```

Look at the output. The VM runs on node 1, which runs RHCOS 10.2, and `LiveMigratable` is `True`. Note the UID and the boot time. The guest runs Fedora 42 with its own kernel, 6.14, which does not depend on the node's.
<!-- ev: vm-on-rhel10 -->

## Step 4: Migrate the VM to the RHCOS 9 node

`virtctl migrate` creates a VMIM for the VM. The script `scripts/wait-migration.sh` waits until the migrations have succeeded and prints their start and end times. Then compare the VMI UID and the boot time with step 3, and read the longest gap between two ticks in the guest.

```sh
virtctl migrate mig-vm -n mig-demo
scripts/wait-migration.sh 1
oc get vmi mig-vm -n mig-demo -o custom-columns=NAME:.metadata.name,NODE:.status.nodeName
echo "before: $MG_UID  after: $(oc get vmi mig-vm -n mig-demo -o jsonpath='{.metadata.uid}')"
scripts/guest.sh mig-vm 'echo "boot: $(uptime -s)"'
scripts/guest.sh mig-vm "$(cat scripts/ticks.sh)"
```

```text
VM mig-vm was scheduled to migrate
NAME                        PHASE       START                  END
kubevirt-migrate-vm-tbgm5   Succeeded   2026-11-14T10:52:02Z   2026-11-14T10:52:03Z
NAME     NODE
mig-vm   sno-v5b-host2.sno-v5b.ibmcloud.private
before: a10b1fd5-e6d4-4ddf-a1e8-a0277c47c2d6  after: a10b1fd5-e6d4-4ddf-a1e8-a0277c47c2d6
boot: 2026-11-14 10:51:32
ticks=268 longest_gap=0.13s
```

Look at the output. The VM moved from node 1 (RHCOS 10.2) to node 2 (RHCOS 9.8). The VMI UID and the boot time are the same, so the guest was not restarted. The tick file kept every tick since boot. The tick file held 268 ticks and the longest gap between two ticks was 0.13 seconds, against a tick every 0.1 seconds. The migration ran for one second.
<!-- ev: migrate-to-rhel9 -->

## Step 5: Migrate the VM back to RHCOS 10

Run the same migration again. The VM returns to the RHCOS 10 node.

```sh
virtctl migrate mig-vm -n mig-demo
scripts/wait-migration.sh 2
oc get vmi mig-vm -n mig-demo -o custom-columns=NAME:.metadata.name,NODE:.status.nodeName
echo "before: $MG_UID  after: $(oc get vmi mig-vm -n mig-demo -o jsonpath='{.metadata.uid}')"
scripts/guest.sh mig-vm 'echo "boot: $(uptime -s)"'
scripts/guest.sh mig-vm "$(cat scripts/ticks.sh)"
```

```text
VM mig-vm was scheduled to migrate
NAME                        PHASE       START                  END
kubevirt-migrate-vm-gx4sz   Succeeded   2026-11-14T10:52:15Z   2026-11-14T10:52:16Z
kubevirt-migrate-vm-tbgm5   Succeeded   2026-11-14T10:52:02Z   2026-11-14T10:52:03Z
NAME     NODE
mig-vm   sno-v5b-host1.sno-v5b.ibmcloud.private
before: a10b1fd5-e6d4-4ddf-a1e8-a0277c47c2d6  after: a10b1fd5-e6d4-4ddf-a1e8-a0277c47c2d6
boot: 2026-11-14 10:51:32
ticks=404 longest_gap=0.15s
```

Look at the output. The VM is back on node 1, the VMI UID and the boot time are unchanged after two migrations, and the tick file held 404 ticks with a longest gap of 0.15 seconds over both migrations.
<!-- ev: migrate-back -->

## Clean-up

Delete the namespace. Remove the label from the node, which moves it back into the `worker` pool and onto the default stream `rhel-10`. The pool drains, rebases and reboots the node. Wait for the update, approve any pending certificate request, delete the pool `rhel9`, and read the final state.

```sh
oc delete namespace mig-demo --wait=true
oc label node $NODE node-role.kubernetes.io/rhel9-
oc wait mcp/worker --for=condition=Updating=True --timeout=5m
oc wait mcp/worker --for=condition=Updated=True --timeout=60m
sleep 30
oc get csr | awk '/Pending/{print $1}' | xargs -r oc adm certificate approve
oc delete mcp rhel9
oc get mcp -o custom-columns=POOL:.metadata.name,STREAM:.spec.osImageStream.name,MACHINES:.status.machineCount,UPDATED:.status.updatedMachineCount
oc get nodes -o custom-columns=NAME:.metadata.name,OS:.status.nodeInfo.osImage,KERNEL:.status.nodeInfo.kernelVersion
rm -f "$MG_DIR/mig-demo" "$MG_DIR/mig-demo.pub"
unset SSH_PUB_KEY MG_UID MG_DIR NODE
oc get namespace mig-demo
```

```text
namespace "mig-demo" deleted
node/sno-v5b-host2.sno-v5b.ibmcloud.private unlabeled
machineconfigpool.machineconfiguration.openshift.io/worker condition met
machineconfigpool.machineconfiguration.openshift.io/worker condition met
certificatesigningrequest.certificates.k8s.io/csr-lhcls approved
machineconfigpool.machineconfiguration.openshift.io "rhel9" deleted
POOL     STREAM   MACHINES   UPDATED
master   <none>   1          1
worker   <none>   1          1
NAME                                     OS                                                           KERNEL
sno-v5b-host1.sno-v5b.ibmcloud.private   Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)   6.12.0-211.73.1.el10_2.x86_64
sno-v5b-host2.sno-v5b.ibmcloud.private   Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)   6.12.0-211.73.1.el10_2.x86_64
Error from server (NotFound): namespaces "mig-demo" not found
```

Look at the output. The node is on RHCOS 10.2 with kernel 6.12 again, the `worker` pool holds one updated machine and sets no stream, the pool `rhel9` is gone and the namespace is not found.
<!-- ev: cleanup -->

## Next steps

- Read Red Hat's [update to RHCOS 10.x](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/machine_configuration/index) chapter for the supported route from RHCOS 9 to RHCOS 10, which changes the cluster default stream.
- Read the [RHCOS 10 tutorial](../rhcos-10/README.md) for what changed on the node.
- Read the [live migration between clusters](../mtv-cross-cluster-live/README.md) tutorial for moving a VM between clusters.

## Where these come from

- Red Hat: Updating the cluster to RHCOS 10.x (machine configuration guide): [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/machine_configuration/index](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/machine_configuration/index)
- Red Hat: OpenShift Virtualization 5.0 release notes: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index)
