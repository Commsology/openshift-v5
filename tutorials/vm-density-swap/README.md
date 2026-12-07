# Run more VMs on a node with swap in OpenShift Virtualization

<!-- evidence: executed where=sno-v5b date=2026-11-14 -->

Provision swap on an OpenShift Virtualization 5.0 worker node, set a 150 percent memory overcommit, then count how many more VMs fit and how much swap they use.

Time: 90 minutes

By the end of this tutorial you will have:

- the swap state of a worker node and its memory overcommit setting, read before any change;
- a count of how many 32 GiB VMs the node accepts with no overcommit;
- a swap file on the worker pool, provisioned with a `MachineConfig`, and an overcommit of 150 percent set in `HyperConverged`;
- a count of how many of the same VMs the node accepts with swap and the overcommit;
- the swap limit of a VM pod, and the swap that the VM pods use under memory pressure;
- a node with the swap and the overcommit removed again.

![On node 2, in the worker pool of the cluster, the MachineConfig 90-worker-swap creates and enables a swap file at /var/tmp/swapfile of 130000 MB. The HyperConverged setting memoryOvercommitPercentage 150 makes each VM pod request about 21.3 GiB for a 32 GiB guest, for twelve VMs in the namespace dens-demo, and those VM pods use the swap when memory is full.](images/vm-density-swap.drawio.svg)

[Download the diagram](images/vm-density-swap.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial.

1. The `MachineConfig` `90-worker-swap` adds the units that create and enable the swap file, and reboots node 2 (step 3).
2. The swap file `/var/tmp/swapfile` of 130000 MB, which the VM pods can use (steps 3 and 6).
3. `memoryOvercommitPercentage` set to 150 in `HyperConverged`, and removed again in the clean-up (step 4).
4. Twelve VMs of 32 GiB in the namespace `dens-demo`, pinned to node 2 (steps 2, 5 and 6).

## Terms used in this page

- **Memory overcommit**: giving VMs more memory than the node requests for them. `memoryOvercommitPercentage` in `HyperConverged` is the percentage of memory that the guest sees compared with the memory that its pod requests. At 150, a VM with 32 GiB requests about 21.3 GiB plus overhead. [Configure higher VM workload density](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-configuring-higher-vm-workload-density)
- **Swap**: disk space that the kernel uses when memory is full. OpenShift Virtualization 5.0 lets VM pods use it, so that the node can accept more requested memory than it has.
- **Limited swap**: the kubelet setting `swapBehavior: LimitedSwap`. A pod of the Burstable QoS class gets a swap limit in proportion to its memory request.
- **virt-launcher pod**: the pod that runs one VM. Its `compute` container holds the QEMU process.
- **Machine config pool**: a group of nodes that receive the same `MachineConfig` objects. A change to a pool reboots its nodes one at a time.
- **virt-platform-autopilot**: the OpenShift Virtualization controller that replaces `wasp-agent` for higher VM density. It writes the kubelet swap settings; you provide the swap storage.

## Before you begin

You need:

- `oc` logged in to a cluster administrator account on a cluster with OpenShift Virtualization 5.0, and `virtctl`, `envsubst`, `jq` and `ssh-keygen` on your workstation.
- A worker node in a worker pool of its own. The `MachineConfig` in step 3 applies to every node in the pool and reboots each one. The tutorial calls this node "node 2": it is the only node in the `worker` pool. Node 1 is in the `master` pool and is not changed.
- About 130 GB of free space under `/var` on that node. The tutorial runs on a node with 256 GB of memory; Red Hat's rule is swap at least equal to the overcommitted memory. [Swap space requirements](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-swap-space-requirements_virt-configuring-higher-vm-workload-density)
- Pull access from the cluster to `quay.io`, for the Fedora container disk.
- The files for this tutorial, in the folder `tutorials/vm-density-swap`. Download them from this page as [openshift-v5-vm-density-swap.tar.gz](../../openshift-v5-vm-density-swap.tar.gz), unpack it, and run the commands from the folder it makes.

The tutorial creates twelve VMs of 32 GiB in the namespace `dens-demo`, pinned to the node. Step 3 reboots the node and the clean-up step reboots it again. Red Hat's page says that memory overcommit can lower performance on a heavily used system. [Configure higher VM workload density](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-configuring-higher-vm-workload-density)

Set the variables, then run every command from `tutorials/vm-density-swap`. Replace the values in angle brackets: the first two are your own paths, and `<node name of node 2>` is the name of the worker node.

```sh
export KUBECONFIG=<path to the kubeconfig file>
export DS_DIR=<path to your working folder>
mkdir -p "$DS_DIR"
export NODE=<node name of node 2>
```

## Step 1: Read the node before any change

Read the nodes, the pools, the memory the node offers to pods, its memory and swap, the kubelet swap setting, and the overcommit setting.

```sh
oc get nodes -o custom-columns=NAME:.metadata.name,OS:.status.nodeInfo.osImage
oc get mcp
oc get node $NODE -o jsonpath='allocatable memory: {.status.allocatable.memory}{"\n"}'
oc debug node/$NODE -q -- chroot /host sh -c 'free -m; swapon --show; cat /etc/openshift/kubelet.conf.d/90-swap.conf'
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.virtualization.higherWorkloadDensity}{"\n"}'
```

```text
NAME                                     OS
sno-v5b-host1.sno-v5b.ibmcloud.private   Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)
sno-v5b-host2.sno-v5b.ibmcloud.private   Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)
NAME     CONFIG                                             UPDATED   UPDATING   DEGRADED   MACHINECOUNT   READYMACHINECOUNT   UPDATEDMACHINECOUNT   DEGRADEDMACHINECOUNT   AGE
master   rendered-master-3d8c1acbbf8ba812b3da6c86e8f14ad3   True      False      False      1              1                   1                     0                      20h
worker   rendered-worker-8efd64345687e395345957488e71bf0b   True      False      False      1              1                   1                     0                      20h
allocatable memory: 253239548Ki
               total        used        free      shared  buff/cache   available
Mem:          257644       10202      251940          89        2603      247441
Swap:              0           0           0
apiVersion: kubelet.config.k8s.io/v1beta1
kind: KubeletConfiguration
failSwapOn: false
memorySwap:
  swapBehavior: LimitedSwap
{"memoryOvercommitPercentage":100}
```

Look at the output. The node has 253239548 KiB (241.5 GiB) of allocatable memory and no swap. The kubelet file `90-swap.conf` already sets `failSwapOn: false` and `swapBehavior: LimitedSwap`, because virt-platform-autopilot manages a `MachineConfig` named `90-worker-swap-online`. The overcommit is 100, so the guest sees the memory that its pod requests.
<!-- ev: baseline -->

## Step 2: Count the VMs that fit with no overcommit

Create twelve VMs of 32 GiB, all pinned to the node. Each VM sets its memory with `spec.domain.memory.guest`, which Red Hat's page requires for overcommit. Wait 150 seconds, count the launcher pods by phase, read the QoS class and memory request of a running pod, and read the scheduler message of a pod that does not fit. Then delete the VMs.

```sh
ssh-keygen -q -t ed25519 -N '' -f "$DS_DIR/dens-demo"
export SSH_PUB_KEY="$(cat "$DS_DIR/dens-demo.pub")"
oc create namespace dens-demo
for i in $(seq -w 1 12); do export NAME=dens-$i; envsubst < manifests/02-vm.yaml | oc apply -f - | tail -n 1; done
sleep 150
oc get pods -n dens-demo -l kubevirt.io=virt-launcher --no-headers | awk '{print $3}' | sort | uniq -c
oc get pods -n dens-demo -l kubevirt.io=virt-launcher -o json | jq -r '[.items[]|select(.status.phase=="Running")][0]|"QoS class: \(.status.qosClass)\nmemory request: \(.spec.containers[]|select(.name=="compute")|.resources.requests.memory)"'
oc get events -n dens-demo --field-selector reason=FailedScheduling -o json | jq -r '[.items[].message]|first'
oc delete vm --all -n dens-demo --wait=true
```

```text
namespace/dens-demo created
virtualmachine.kubevirt.io/dens-01 created
virtualmachine.kubevirt.io/dens-02 created
virtualmachine.kubevirt.io/dens-03 created
virtualmachine.kubevirt.io/dens-04 created
virtualmachine.kubevirt.io/dens-05 created
virtualmachine.kubevirt.io/dens-06 created
virtualmachine.kubevirt.io/dens-07 created
virtualmachine.kubevirt.io/dens-08 created
virtualmachine.kubevirt.io/dens-09 created
virtualmachine.kubevirt.io/dens-10 created
virtualmachine.kubevirt.io/dens-11 created
virtualmachine.kubevirt.io/dens-12 created
   5 Pending
   7 Running
QoS class: Burstable
memory request: 33036Mi
0/2 nodes are available: 1 Insufficient memory, 1 node(s) didn't match Pod's node affinity/selector. no new claims to deallocate, preemption: 0/2 nodes are available: 1 No preemption victims found for incoming pod, 1 Preemption is not helpful for scheduling.
virtualmachine.kubevirt.io "dens-01" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-02" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-03" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-04" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-05" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-06" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-07" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-08" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-09" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-10" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-11" deleted from dens-demo namespace
virtualmachine.kubevirt.io "dens-12" deleted from dens-demo namespace
```

Look at the output. 7 of the 12 pods run and 5 stay `Pending`. Each pod requests 33036Mi: 32768Mi for the guest and 268Mi of overhead. The scheduler message for the others is `Insufficient memory`. The pod has the QoS class `Burstable`.
<!-- ev: density-100 -->

## Step 3: Provision a swap file

The manifest `manifests/01-swap-machineconfig.yaml` is Red Hat's file-based swap example with `SWAP_SIZE_MB=130000`. It adds two units to every node of the `worker` pool: one creates a 130000 MB file at `/var/tmp/swapfile`, formats it and enables it, and the other enables it on each later boot. 130000 MB is about 50 percent of the node's 257644 MiB of memory, close to the swap that Red Hat's formula gives for a 150 percent overcommit. [Swap space requirements](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-swap-space-requirements_virt-configuring-higher-vm-workload-density) Applying it makes the pool drain and reboot the node.

The first `oc wait` waits for the pool to start the update. The second waits for it to finish. A node that comes back with a different address asks for a new kubelet serving certificate; until a person approves the request, `oc debug` and `oc exec` on that node fail with a certificate error. The approve command clears any pending request.

```sh
oc apply -f manifests/01-swap-machineconfig.yaml
oc wait mcp/worker --for=condition=Updating=True --timeout=5m
oc wait mcp/worker --for=condition=Updated=True --timeout=40m
sleep 30
oc get csr | awk '/Pending/{print $1}' | xargs -r oc adm certificate approve
oc get mcp worker
oc get nodes
oc debug node/$NODE -q -- chroot /host sh -c 'free -m; swapon --show'
```

```text
machineconfig.machineconfiguration.openshift.io/90-worker-swap created
machineconfigpool.machineconfiguration.openshift.io/worker condition met
machineconfigpool.machineconfiguration.openshift.io/worker condition met
certificatesigningrequest.certificates.k8s.io/csr-whfjs approved
NAME     CONFIG                                             UPDATED   UPDATING   DEGRADED   MACHINECOUNT   READYMACHINECOUNT   UPDATEDMACHINECOUNT   DEGRADEDMACHINECOUNT   AGE
worker   rendered-worker-44595b92ff1adf11996ee0a44f454aa8   True      False      False      1              1                   1                     0                      20h
NAME                                     STATUS   ROLES                         AGE    VERSION
sno-v5b-host1.sno-v5b.ibmcloud.private   Ready    control-plane,master,worker   20h    v1.36.5
sno-v5b-host2.sno-v5b.ibmcloud.private   Ready    worker                        113m   v1.36.5
               total        used        free      shared  buff/cache   available
Mem:          257644       10359      251795          89        2580      247284
Swap:         129999           0      129999
NAME              TYPE SIZE USED PRIO
/var/tmp/swapfile file 127G   0B   -2
```

Look at the output. The pool is `Updated` and the node is `Ready`. The node shows 129999 MiB of swap on `/var/tmp/swapfile`, none of it used.
<!-- ev: swap-provisioned -->

## Step 4: Set the memory overcommit

Patch `HyperConverged` to 150. HyperConverged passes the value to the `KubeVirt` object. Read both.

```sh
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type=json -p '[{"op":"replace","path":"/spec/virtualization/higherWorkloadDensity/memoryOvercommitPercentage","value":150}]'
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.virtualization.higherWorkloadDensity}{"\n"}'
oc get kubevirt kubevirt-kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.configuration.developerConfiguration.memoryOvercommit}{"\n"}'
```

```text
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
{"memoryOvercommitPercentage":150}
150
```

Look at the output. `HyperConverged` and `KubeVirt` both read 150. The change needs no node reboot.
<!-- ev: overcommit-set -->

## Step 5: Count the VMs that fit with swap and 150 percent overcommit

Create the same twelve VMs. Wait 150 seconds and read the same values, then read the swap limit of the `compute` container of a running pod. The VMs created in step 2 were deleted, so every pod is new and uses the new request.

```sh
for i in $(seq -w 1 12); do export NAME=dens-$i; envsubst < manifests/02-vm.yaml | oc apply -f - | tail -n 1; done
sleep 150
oc get pods -n dens-demo -l kubevirt.io=virt-launcher --no-headers | awk '{print $3}' | sort | uniq -c
oc get pods -n dens-demo -l kubevirt.io=virt-launcher -o json | jq -r '[.items[]|select(.status.phase=="Running")][0]|"QoS class: \(.status.qosClass)\nmemory request: \(.spec.containers[]|select(.name=="compute")|.resources.requests.memory)"'
oc get events -n dens-demo --field-selector reason=FailedScheduling -o json | jq -r '[.items[].message]|first'
oc exec -n dens-demo $(oc get pods -n dens-demo -l kubevirt.io=virt-launcher --field-selector status.phase=Running -o name | head -n 1) -c compute -- cat /sys/fs/cgroup/memory.swap.max
```

```text
virtualmachine.kubevirt.io/dens-01 created
virtualmachine.kubevirt.io/dens-02 created
virtualmachine.kubevirt.io/dens-03 created
virtualmachine.kubevirt.io/dens-04 created
virtualmachine.kubevirt.io/dens-05 created
virtualmachine.kubevirt.io/dens-06 created
virtualmachine.kubevirt.io/dens-07 created
virtualmachine.kubevirt.io/dens-08 created
virtualmachine.kubevirt.io/dens-09 created
virtualmachine.kubevirt.io/dens-10 created
virtualmachine.kubevirt.io/dens-11 created
virtualmachine.kubevirt.io/dens-12 created
   1 Pending
  11 Running
QoS class: Burstable
memory request: 23187510613
0/2 nodes are available: 1 Insufficient memory, 1 node(s) didn't match Pod's node affinity/selector. no new claims to deallocate, preemption: 0/2 nodes are available: 1 No preemption victims found for incoming pod, 1 Preemption is not helpful for scheduling.
11699761152
```

Look at the output. 11 of the 12 pods run, against 7 in step 2, and one stays `Pending` for `Insufficient memory`. Each pod requests 23187510613 bytes, 21.6 GiB: 32 GiB divided by 1.5, plus overhead. The `memory.swap.max` file of the container reads 11699761152 bytes, 10.9 GiB, the swap that this pod may use.
<!-- ev: density-150 -->
<!-- ev: swap-limit -->

## Step 6: Fill the node's memory and read the swap

Each running VM now runs a Python process that allocates 24 GiB and writes to every page of it. Eleven VMs touch 264 GiB, which is more than the 246 GiB of free memory that the node showed before the change. Wait 150 seconds, then read the node's memory and swap, add up the swap that the VM pods use, and check that the VMs and the node are still up.

```sh
oc debug node/$NODE -q -- chroot /host sh -c 'free -m; swapon --show'
for v in $(oc get vmi -n dens-demo -o json | jq -r '.items[]|select(.status.phase=="Running")|.metadata.name'); do for i in $(seq 1 30); do scripts/guest.sh $v true && break; sleep 10; done; scripts/guest.sh $v "$(cat scripts/touch-memory.sh)"; done
sleep 150
oc debug node/$NODE -q -- chroot /host sh -c 'free -m; swapon --show'
for p in $(oc get pods -n dens-demo -l kubevirt.io=virt-launcher --field-selector status.phase=Running -o name); do oc exec -n dens-demo $p -c compute -- cat /sys/fs/cgroup/memory.swap.current; done | awk '{s+=$1} END {printf "swap in use by VM pods: %.1f GiB\n", s/2^30}'
oc get vmi -n dens-demo -o custom-columns=NAME:.metadata.name,PHASE:.status.phase,NODE:.status.nodeName
oc get nodes
```

```text
               total        used        free      shared  buff/cache   available
Mem:          257644       26048      235651          95        3496      231595
Swap:         129999           0      129999
NAME              TYPE SIZE USED PRIO
/var/tmp/swapfile file 127G   0B   -2
touching started
touching started
touching started
touching started
touching started
touching started
touching started
touching started
touching started
touching started
touching started
               total        used        free      shared  buff/cache   available
Mem:          257644      256826        5991          93        1253         817
Swap:         129999       37895       92104
NAME              TYPE SIZE USED PRIO
/var/tmp/swapfile file 127G  37G   -2
swap in use by VM pods: 36.9 GiB
NAME      PHASE        NODE
dens-01   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-02   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-03   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-04   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-05   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-06   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-07   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-08   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-09   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-10   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-11   Running      sno-v5b-host2.sno-v5b.ibmcloud.private
dens-12   Scheduling   <none>
NAME                                     STATUS   ROLES                         AGE    VERSION
sno-v5b-host1.sno-v5b.ibmcloud.private   Ready    control-plane,master,worker   21h    v1.36.5
sno-v5b-host2.sno-v5b.ibmcloud.private   Ready    worker                        119m   v1.36.5
```

Look at the output. Before the VMs touched memory the node showed 0 swap used. After 150 seconds the node showed 256826 MiB used, 5991 MiB free and 37 GiB of swap in use. The VM pods account for 36.9 GiB of it. The 11 VMs kept running and the node stayed `Ready`.
<!-- ev: swap-used -->

## Clean-up

Delete the namespace, which deletes the VMs. Remove the overcommit setting as Red Hat's page does, which returns it to the default of 100. Delete the swap `MachineConfig`, wait for the reboot, approve any pending certificate request, and delete the swap file, which Red Hat's removal steps leave on the disk. Then remove the key and read the final state.

```sh
oc delete namespace dens-demo --wait=true
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type=json -p '[{"op":"remove","path":"/spec/virtualization/higherWorkloadDensity"}]'
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.virtualization.higherWorkloadDensity}{"\n"}'
oc delete machineconfig 90-worker-swap
oc wait mcp/worker --for=condition=Updating=True --timeout=5m
oc wait mcp/worker --for=condition=Updated=True --timeout=40m
sleep 30
oc get csr | awk '/Pending/{print $1}' | xargs -r oc adm certificate approve
oc get nodes -o wide
oc debug node/$NODE -q -- chroot /host sh -c 'rm -f /var/tmp/swapfile; free -m; swapon --show; ls /var/tmp/swapfile 2>&1 || echo "no swapfile"'
rm -f "$DS_DIR/dens-demo" "$DS_DIR/dens-demo.pub"
unset SSH_PUB_KEY NAME DS_DIR NODE
oc get namespace dens-demo
oc get machineconfig | grep swap
```

```text
namespace "dens-demo" deleted
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
{"memoryOvercommitPercentage":100}
machineconfig.machineconfiguration.openshift.io "90-worker-swap" deleted
machineconfigpool.machineconfiguration.openshift.io/worker condition met
machineconfigpool.machineconfiguration.openshift.io/worker condition met
certificatesigningrequest.certificates.k8s.io/csr-226m6 approved
NAME                                     STATUS   ROLES                         AGE    VERSION   INTERNAL-IP     EXTERNAL-IP   OS-IMAGE                                                     KERNEL-VERSION                          CONTAINER-RUNTIME
sno-v5b-host1.sno-v5b.ibmcloud.private   Ready    control-plane,master,worker   21h    v1.36.5   10.243.128.17   <none>        Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)   6.12.0-211.73.1.el10_2.x86_64 (amd64)   cri-o://1.36.7-202610292257.p2.g9186725.assembly.stream.el10
sno-v5b-host2.sno-v5b.ibmcloud.private   Ready    worker                        125m   v1.36.5   10.243.64.5     <none>        Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)   6.12.0-211.73.1.el10_2.x86_64 (amd64)   cri-o://1.36.7-202610292257.p2.g9186725.assembly.stream.el10
               total        used        free      shared  buff/cache   available
Mem:          257644       10257      251876          89        2622      247387
Swap:              0           0           0
ls: cannot access '/var/tmp/swapfile': No such file or directory
no swapfile
Error from server (NotFound): namespaces "dens-demo" not found
90-worker-swap-online                                                                         3.5.0             20h
```

Look at the output. The overcommit is back to 100 and the node has no swap and no swap file. The node is `Ready` and the namespace is gone. The `MachineConfig` `90-worker-swap-online` stays: virt-platform-autopilot owns it and had created it before the tutorial.
<!-- ev: cleanup -->

## Next steps

- Read Red Hat's page on [higher VM workload density](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-configuring-higher-vm-workload-density), which also describes swap on a dedicated NVMe partition for production use.
- Read about the other autopilot options in [virt platform autopilot](../virt-autopilot/README.md).
- Move a running VM to a node with free memory with [live migration between RHCOS 9 and RHCOS 10 nodes](../vm-live-migration-rhcos/README.md).

## Where these come from

- Red Hat: Configure higher VM workload density: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-configuring-higher-vm-workload-density](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-configuring-higher-vm-workload-density)
- Red Hat: Swap space requirements: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-swap-space-requirements_virt-configuring-higher-vm-workload-density](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-swap-space-requirements_virt-configuring-higher-vm-workload-density)
