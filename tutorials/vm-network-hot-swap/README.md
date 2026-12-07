# Hot swap a running VM network in OpenShift Virtualization

<!-- evidence: executed where=sno-v5b date=2026-11-14 -->

Change the secondary network of a running OpenShift Virtualization 5.0 VM with one patch, and check that the VM keeps running and keeps its MAC address.

Time: 30 minutes

By the end of this tutorial you will have:

- two isolated Linux bridge networks that span two nodes;
- a running VM moved from one network to the other with one patch, and the live migration that the patch starts;
- proof that the VM kept its VMI, boot time and MAC address;
- a measure of how long the VM is off the network during a swap;
- a clean-up that removes everything the tutorial created.

![Two nodes each hold the Linux bridges hs-br-a on net-a and hs-br-b on net-b, joined across the nodes by VXLAN tunnels 100 and 200. On node 1 the VM hs-peer-a is on hs-br-a. On node 2 the VM hs-mover is on hs-br-a and the VM hs-peer-b is on hs-br-b. A dashed arrow shows hs-mover swapping to net-b.](images/vm-network-hot-swap.drawio.svg)

[Download the diagram](images/vm-network-hot-swap.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels are already there.

1. The Linux bridges `hs-br-a` and `hs-br-b` exist on each node. Each pair is one network across both nodes, joined by a VXLAN tunnel.
2. The three VMs: `hs-mover` starts on `net-a`, `hs-peer-a` is on `net-a` and `hs-peer-b` is on `net-b`.

## Terms used in this page

- **Hot swap**: changing `spec.template.spec.networks[].multus.networkName` of a running VM to another network. OpenShift Virtualization live migrates the VM to apply the change. [Hot swapping a virtual machine secondary network](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-hot-swap-vm-secondary-network)
- **NAD**: a `NetworkAttachmentDefinition`, the object that describes a secondary network. A VM names a NAD to join that network.
- **Linux bridge network**: a secondary network made by the `cnv-bridge` plugin. It connects the VM to a Linux bridge on the node.
- **VXLAN**: a tunnel that carries Ethernet frames inside UDP packets between two nodes. The tutorial uses one tunnel per network to make each bridge one network across both nodes.
- **VMIM**: a `VirtualMachineInstanceMigration`, the object that records one live migration.
- **STP**: the Spanning Tree Protocol. A Linux bridge with STP on holds a newly attached port out of forwarding for a timer period.

## Before you begin

You need:

- `oc` logged in to a cluster administrator account on a cluster with OpenShift Virtualization 5.0 and the NMState Operator 5.0. The cluster needs at least two nodes that can run VMs, with UDP traffic allowed between them on port 4789.
- `virtctl` 1.9 or later, `envsubst` and `ssh-keygen` on your workstation.
- Pull access from the cluster to `quay.io`, for the Fedora container disk.
- A working folder for the tutorial's SSH key. The tutorial reads its path from `HS_DIR`.
- The files for this tutorial, in the folder `tutorials/vm-network-hot-swap`. Download them from this page as [openshift-v5-vm-network-hot-swap.tar.gz](../../openshift-v5-vm-network-hot-swap.tar.gz), unpack it, and run the commands from the folder it makes.

The tutorial uses two nodes. `<NODE1>` and `<NODE2>` are their full names as `oc get nodes` prints them. `<NODE1_IP>` and `<NODE2_IP>` are their node addresses. In `manifests/01-bridges.yaml` and `manifests/04-remove-bridges.yaml`, replace the two node names and the two `remote` addresses with your own. In `manifests/03-vms.yaml`, replace the node names in the `nodeSelector` and the `nodeAffinity`. The commands that run on a node use `<NODE1>` and `<NODE2>` in the same way.

The tutorial creates two NMState policies, a namespace `hs-demo` with two networks and three VMs. The VMs use a container disk, so they need no storage class and no volume. A VM with a container disk can live migrate.

Set the variables, then run every command from `tutorials/vm-network-hot-swap`. Replace the two values in angle brackets with your own paths.

```sh
export KUBECONFIG=<path to the kubeconfig file>
export HS_DIR=<path to your working folder>
mkdir -p "$HS_DIR"
```

## Step 1: Build two isolated networks across both nodes

A swap needs two networks that a VM can join. The policies in `manifests/01-bridges.yaml` create the same two Linux bridges on each node: `hs-br-a` and `hs-br-b`. Each bridge has one VXLAN port that points at the other node, with VXLAN ID 100 for `hs-br-a` and 200 for `hs-br-b`. A VM on `hs-br-a` on one node therefore shares one Ethernet segment with a VM on `hs-br-a` on the other node, and cannot see `hs-br-b`. The VXLAN ports and the bridges use MTU 1450, because the tunnel adds 50 bytes to each frame. The policies turn STP off. Step 6 shows why.

```sh
oc get nodes -o custom-columns=NAME:.metadata.name,IP:.status.addresses[0].address
oc get csv -n openshift-cnv -o custom-columns=NAME:.metadata.name,PHASE:.status.phase
oc apply -f manifests/01-bridges.yaml
oc wait nncp/hotswap-host1 nncp/hotswap-host2 --for=condition=Available --timeout=3m
oc get nncp
for n in <NODE1> <NODE2>; do oc debug node/$n -q -- chroot /host sh -c 'ip -br link | grep "hs-"; cat /sys/class/net/hs-br-a/bridge/stp_state'; done
```

```text
NAME                                     IP
sno-v5b-host1.sno-v5b.ibmcloud.private   10.243.128.17
sno-v5b-host2.sno-v5b.ibmcloud.private   10.243.64.5
NAME                                      PHASE
kubevirt-hyperconverged-operator.v5.0.0   Succeeded
nodenetworkconfigurationpolicy.nmstate.io/hotswap-host1 created
nodenetworkconfigurationpolicy.nmstate.io/hotswap-host2 created
nodenetworkconfigurationpolicy.nmstate.io/hotswap-host1 condition met
nodenetworkconfigurationpolicy.nmstate.io/hotswap-host2 condition met
NAME            STATUS      REASON
hotswap-host1   Available   SuccessfullyConfigured
hotswap-host2   Available   SuccessfullyConfigured
hs-br-a          UP             da:2e:fe:f2:84:2f <BROADCAST,MULTICAST,UP,LOWER_UP> 
hs-vx-a          UNKNOWN        da:2e:fe:f2:84:2f <BROADCAST,MULTICAST,UP,LOWER_UP> 
hs-br-b          UP             62:b7:b5:5a:7d:34 <BROADCAST,MULTICAST,UP,LOWER_UP> 
hs-vx-b          UNKNOWN        62:b7:b5:5a:7d:34 <BROADCAST,MULTICAST,UP,LOWER_UP> 
0
hs-br-a          UP             d2:15:eb:fc:1e:d6 <BROADCAST,MULTICAST,UP,LOWER_UP> 
hs-vx-a          UNKNOWN        d2:15:eb:fc:1e:d6 <BROADCAST,MULTICAST,UP,LOWER_UP> 
hs-br-b          UP             8a:6a:5b:db:13:e8 <BROADCAST,MULTICAST,UP,LOWER_UP> 
hs-vx-b          UNKNOWN        8a:6a:5b:db:13:e8 <BROADCAST,MULTICAST,UP,LOWER_UP> 
0
```

Look at the output. Both policies report `Available`. Each node shows the four interfaces `hs-br-a`, `hs-vx-a`, `hs-br-b` and `hs-vx-b`, and the `0` is the STP state of `hs-br-a`: STP is off.
<!-- ev: bridges-ready -->

## Step 2: Create the networks and three VMs

The manifest `manifests/02-networks.yaml` creates the namespace `hs-demo` and two NADs, `net-a` and `net-b`. Each NAD uses the `cnv-bridge` plugin on one of the bridges. The manifest `manifests/03-vms.yaml` creates three Fedora 42 VMs:

- `hs-mover` is the VM that you swap. It starts on `net-a` with the address `10.100.1.10`, and prefers node 2.
- `hs-peer-a` is on `net-a` with the address `10.100.1.11`, pinned to node 1.
- `hs-peer-b` is on `net-b` with the address `10.100.1.12`, pinned to node 2.

All three use the same subnet, `10.100.1.0/24`, on the interface `lan0`. The guest address stays valid after a swap, so the guest needs no reconfiguration. The VMs differ only in which Ethernet segment they sit on. Each interface has a fixed MAC address, and cloud-init matches the interface by that address.

The create step makes an SSH key, because the checks run commands inside the guests with `virtctl ssh`. The loop retries until each guest accepts a login.

```sh
ssh-keygen -q -t ed25519 -N '' -f "$HS_DIR/hs-demo"
export SSH_PUB_KEY="$(cat "$HS_DIR/hs-demo.pub")"
oc apply -f manifests/02-networks.yaml
envsubst < manifests/03-vms.yaml | oc apply -f -
oc wait vmi/hs-mover vmi/hs-peer-a vmi/hs-peer-b -n hs-demo --for=condition=Ready --timeout=10m
for v in hs-mover hs-peer-a hs-peer-b; do for i in $(seq 1 30); do scripts/guest.sh $v true && break; sleep 10; done; done
oc get vmi -n hs-demo -o custom-columns=NAME:.metadata.name,NODE:.status.nodeName,NETWORK:.spec.networks[1].multus.networkName
```

```text
namespace/hs-demo created
networkattachmentdefinition.k8s.cni.cncf.io/net-a created
networkattachmentdefinition.k8s.cni.cncf.io/net-b created
virtualmachine.kubevirt.io/hs-mover created
virtualmachine.kubevirt.io/hs-peer-a created
virtualmachine.kubevirt.io/hs-peer-b created
virtualmachineinstance.kubevirt.io/hs-mover condition met
virtualmachineinstance.kubevirt.io/hs-peer-a condition met
virtualmachineinstance.kubevirt.io/hs-peer-b condition met
NAME        NODE                                     NETWORK
hs-mover    sno-v5b-host2.sno-v5b.ibmcloud.private   net-a
hs-peer-a   sno-v5b-host1.sno-v5b.ibmcloud.private   net-a
hs-peer-b   sno-v5b-host2.sno-v5b.ibmcloud.private   net-b
```

Look at the output. `hs-mover` is on `net-a`, on a different node from `hs-peer-a`. Traffic between them crosses the VXLAN tunnel. `hs-peer-b` is on `net-b`.

## Step 3: Record the VM before the swap

Read the VMI UID, the guest's boot time and the interface. The UID names this running copy of the VM, and a restart creates a new one. Then ping both peers. Replies show that the VM is on the same Ethernet segment as that peer.

```sh
export HS_UID=$(oc get vmi hs-mover -n hs-demo -o jsonpath='{.metadata.uid}')
echo "vmi: $HS_UID"
scripts/guest.sh hs-mover 'echo "boot: $(uptime -s)"; ip -br link show lan0; ip -br addr show lan0'
scripts/guest.sh hs-mover 'ping -c 3 -W 1 10.100.1.11; ping -c 3 -W 1 10.100.1.12'
```

```text
vmi: d4389584-2476-4962-a4ad-c506961f68a6
boot: 2026-11-14 09:14:37
lan0             UP             02:00:00:00:10:10 <BROADCAST,MULTICAST,UP,LOWER_UP> 
lan0             UP             10.100.1.10/24 fe80::ff:fe00:1010/64 
PING 10.100.1.11 (10.100.1.11) 56(84) bytes of data.
64 bytes from 10.100.1.11: icmp_seq=1 ttl=64 time=2.07 ms
64 bytes from 10.100.1.11: icmp_seq=2 ttl=64 time=1.14 ms
64 bytes from 10.100.1.11: icmp_seq=3 ttl=64 time=1.11 ms

--- 10.100.1.11 ping statistics ---
3 packets transmitted, 3 received, 0% packet loss, time 2002ms
rtt min/avg/max/mdev = 1.114/1.439/2.067/0.443 ms
PING 10.100.1.12 (10.100.1.12) 56(84) bytes of data.

--- 10.100.1.12 ping statistics ---
3 packets transmitted, 0 received, 100% packet loss, time 2026ms
```

Look at the output. Note the UID, the boot time and the MAC address `02:00:00:00:10:10`. `hs-peer-a` answered all three pings and `hs-peer-b` answered none, because it is on the other network.
<!-- ev: before-swap -->

## Step 4: Swap the VM to net-b

Start a ping from the guest to each peer, every 0.2 seconds, and log the reply times. Then patch the VM so that the interface `lan` names `net-b`. The patch changes only the network name. The VM controller adds the condition `MigrationRequired` and starts a live migration. The script `scripts/wait-migration.sh` waits until the migration has succeeded and prints its start and end times.

```sh
scripts/guest.sh hs-mover 'nohup sh -c "ping -D -i 0.2 10.100.1.11 > /tmp/ping-a.log 2>&1" >/dev/null 2>&1 & nohup sh -c "ping -D -i 0.2 10.100.1.12 > /tmp/ping-b.log 2>&1" >/dev/null 2>&1 & sleep 2; echo pings started'
oc patch vm hs-mover -n hs-demo --type=json -p '[{"op":"replace","path":"/spec/template/spec/networks/1/multus/networkName","value":"net-b"}]'
oc get vm hs-mover -n hs-demo -o jsonpath='{.status.conditions[?(@.type=="MigrationRequired")]}{"\n"}'
scripts/wait-migration.sh 1
oc get vmi -n hs-demo -o custom-columns=NAME:.metadata.name,NODE:.status.nodeName,NETWORK:.spec.networks[1].multus.networkName
```

```text
pings started
virtualmachine.kubevirt.io/hs-mover patched
{"lastProbeTime":null,"lastTransitionTime":"2026-11-14T09:15:15Z","reason":"AutoMigrationDueToLiveUpdate","status":"True","type":"MigrationRequired"}
NAME                             PHASE       START                  END
kubevirt-workload-update-btxnn   Succeeded   2026-11-14T09:15:27Z   2026-11-14T09:15:28Z
NAME        NODE                                     NETWORK
hs-mover    sno-v5b-host1.sno-v5b.ibmcloud.private   net-b
hs-peer-a   sno-v5b-host1.sno-v5b.ibmcloud.private   net-a
hs-peer-b   sno-v5b-host2.sno-v5b.ibmcloud.private   net-b
```

Look at the output. The condition has the reason `AutoMigrationDueToLiveUpdate`. The migration moved `hs-mover` from node 2 to node 1, and the VMI now names `net-b`. The migration ran for one second.
<!-- ev: swap-migration -->

Now check the guest. The VMI UID, the boot time and the MAC address must match step 3. Then read the ping logs and ping both peers again.

```sh
echo "before: $HS_UID  after: $(oc get vmi hs-mover -n hs-demo -o jsonpath='{.metadata.uid}')"
scripts/guest.sh hs-mover 'echo "boot: $(uptime -s)"; ip -br link show lan0; ip -br addr show lan0'
scripts/guest.sh hs-mover "$(cat scripts/ping-times.sh)"
scripts/guest.sh hs-mover 'ping -c 3 -W 1 10.100.1.12; ping -c 3 -W 1 10.100.1.11'
```

```text
before: d4389584-2476-4962-a4ad-c506961f68a6  after: d4389584-2476-4962-a4ad-c506961f68a6
boot: 2026-11-14 09:14:37
lan0             UP             02:00:00:00:10:10 <BROADCAST,MULTICAST,UP,LOWER_UP> 
lan0             UP             10.100.1.10/24 fe80::ff:fe00:1010/64 
peer-a: replies=77 first=09:15:13 last=09:15:28
peer-b: replies=12 first=09:15:29 last=09:15:31
PING 10.100.1.12 (10.100.1.12) 56(84) bytes of data.
64 bytes from 10.100.1.12: icmp_seq=1 ttl=64 time=1.04 ms
64 bytes from 10.100.1.12: icmp_seq=2 ttl=64 time=1.29 ms
64 bytes from 10.100.1.12: icmp_seq=3 ttl=64 time=1.24 ms

--- 10.100.1.12 ping statistics ---
3 packets transmitted, 3 received, 0% packet loss, time 2003ms
rtt min/avg/max/mdev = 1.036/1.188/1.288/0.109 ms
PING 10.100.1.11 (10.100.1.11) 56(84) bytes of data.

--- 10.100.1.11 ping statistics ---
3 packets transmitted, 0 received, 100% packet loss, time 2065ms
```

Look at the output. The VMI UID, the boot time and the MAC address are the same as in step 3, so the guest was not restarted. The replies from `hs-peer-a` stopped in the second the migration ended. The replies from `hs-peer-b` began one second later. The VM was off the network for about one second. After the swap, `hs-peer-b` answers and `hs-peer-a` does not.
<!-- ev: guest-unchanged -->
<!-- ev: connectivity-moves -->

## Step 5: Swap the VM back to net-a

Run the same patch with `net-a`. A second migration moves `hs-mover` back, and the VMIM list now holds two migrations.

```sh
scripts/guest.sh hs-mover 'nohup sh -c "ping -D -i 0.2 10.100.1.11 > /tmp/ping-a.log 2>&1" >/dev/null 2>&1 & nohup sh -c "ping -D -i 0.2 10.100.1.12 > /tmp/ping-b.log 2>&1" >/dev/null 2>&1 & sleep 2; echo pings started'
oc patch vm hs-mover -n hs-demo --type=json -p '[{"op":"replace","path":"/spec/template/spec/networks/1/multus/networkName","value":"net-a"}]'
scripts/wait-migration.sh 2
oc get vmi -n hs-demo -o custom-columns=NAME:.metadata.name,NODE:.status.nodeName,NETWORK:.spec.networks[1].multus.networkName
echo "before: $HS_UID  after: $(oc get vmi hs-mover -n hs-demo -o jsonpath='{.metadata.uid}')"
scripts/guest.sh hs-mover "$(cat scripts/ping-times.sh)"
scripts/guest.sh hs-mover 'ping -c 3 -W 1 10.100.1.11; ping -c 3 -W 1 10.100.1.12'
```

```text
pings started
virtualmachine.kubevirt.io/hs-mover patched
NAME                             PHASE       START                  END
kubevirt-workload-update-2wgxc   Succeeded   2026-11-14T09:15:50Z   2026-11-14T09:15:51Z
kubevirt-workload-update-btxnn   Succeeded   2026-11-14T09:15:27Z   2026-11-14T09:15:28Z
NAME        NODE                                     NETWORK
hs-mover    sno-v5b-host2.sno-v5b.ibmcloud.private   net-a
hs-peer-a   sno-v5b-host1.sno-v5b.ibmcloud.private   net-a
hs-peer-b   sno-v5b-host2.sno-v5b.ibmcloud.private   net-b
before: d4389584-2476-4962-a4ad-c506961f68a6  after: d4389584-2476-4962-a4ad-c506961f68a6
peer-a: replies=17 first=09:15:51 last=09:15:53
peer-b: replies=66 first=09:15:38 last=09:15:51
PING 10.100.1.11 (10.100.1.11) 56(84) bytes of data.
64 bytes from 10.100.1.11: icmp_seq=1 ttl=64 time=0.955 ms
64 bytes from 10.100.1.11: icmp_seq=2 ttl=64 time=1.11 ms
64 bytes from 10.100.1.11: icmp_seq=3 ttl=64 time=0.946 ms

--- 10.100.1.11 ping statistics ---
3 packets transmitted, 3 received, 0% packet loss, time 2002ms
rtt min/avg/max/mdev = 0.946/1.002/1.105/0.072 ms
PING 10.100.1.12 (10.100.1.12) 56(84) bytes of data.

--- 10.100.1.12 ping statistics ---
3 packets transmitted, 0 received, 100% packet loss, time 2065ms
```

Look at the output. The VMI UID is unchanged after two migrations. The replies from `hs-peer-b` stopped when the second migration ended, and the replies from `hs-peer-a` began in the same second. The VM is back on node 2 and on `net-a`.
<!-- ev: swap-back -->

## Step 6: See why the bridges have STP off

A Linux bridge with STP on holds a new port in the listening and learning states before it forwards frames. A live migration attaches the VM to the bridge on the target node as a new port. Turn STP on for the four bridges, swap to `net-b` again, and read when the first reply from `hs-peer-b` arrives. Then turn STP off again.

```sh
for n in <NODE1> <NODE2>; do oc debug node/$n -q -- chroot /host sh -c 'for b in hs-br-a hs-br-b; do ip link set $b type bridge stp_state 1; done; cat /sys/class/net/hs-br-b/bridge/stp_state'; done
scripts/guest.sh hs-mover 'nohup sh -c "ping -D -i 0.2 10.100.1.11 > /tmp/ping-a.log 2>&1" >/dev/null 2>&1 & nohup sh -c "ping -D -i 0.2 10.100.1.12 > /tmp/ping-b.log 2>&1" >/dev/null 2>&1 & sleep 2; echo pings started'
oc patch vm hs-mover -n hs-demo --type=json -p '[{"op":"replace","path":"/spec/template/spec/networks/1/multus/networkName","value":"net-b"}]'
scripts/wait-migration.sh 3
until scripts/guest.sh hs-mover 'grep -q "bytes from" /tmp/ping-b.log'; do sleep 2; done
scripts/guest.sh hs-mover "$(cat scripts/ping-times.sh)"
for n in <NODE1> <NODE2>; do oc debug node/$n -q -- chroot /host sh -c 'for b in hs-br-a hs-br-b; do ip link set $b type bridge stp_state 0; done; cat /sys/class/net/hs-br-b/bridge/stp_state'; done
```

```text
1
1
pings started
virtualmachine.kubevirt.io/hs-mover patched
NAME                             PHASE       START                  END
kubevirt-workload-update-2rcb7   Succeeded   2026-11-14T09:16:20Z   2026-11-14T09:16:21Z
kubevirt-workload-update-2wgxc   Succeeded   2026-11-14T09:15:50Z   2026-11-14T09:15:51Z
kubevirt-workload-update-btxnn   Succeeded   2026-11-14T09:15:27Z   2026-11-14T09:15:28Z
peer-a: replies=77 first=09:16:05 last=09:16:20
peer-b: replies=24 first=09:16:51 last=09:16:54
0
0
```

Look at the output. The first reply from `hs-peer-b` came 30 seconds after the migration ended. With STP off the same swap took one second. Any Linux bridge network that you use for hot swap needs STP off, or each swap costs 30 seconds of network downtime.
<!-- ev: stp-delay -->

## Clean-up

Delete the namespace, which deletes the VMs and NADs. Then apply the removal policies, which delete the bridges and tunnels from both nodes, and delete the policies. Check that no `hs-` interface is left, and remove the SSH key.

```sh
oc delete namespace hs-demo
oc apply -f manifests/04-remove-bridges.yaml
oc wait nncp/hotswap-host1 nncp/hotswap-host2 --for=condition=Available --timeout=3m
oc delete nncp hotswap-host1 hotswap-host2
for n in <NODE1> <NODE2>; do oc debug node/$n -q -- chroot /host sh -c 'ip -br link | grep "hs-" || echo "no hs- interfaces"'; done
rm -f "$HS_DIR/hs-demo" "$HS_DIR/hs-demo.pub"
unset SSH_PUB_KEY HS_UID HS_DIR
oc get namespace hs-demo
oc get nncp
```

```text
namespace "hs-demo" deleted
nodenetworkconfigurationpolicy.nmstate.io/hotswap-host1 configured
nodenetworkconfigurationpolicy.nmstate.io/hotswap-host2 configured
nodenetworkconfigurationpolicy.nmstate.io/hotswap-host1 condition met
nodenetworkconfigurationpolicy.nmstate.io/hotswap-host2 condition met
nodenetworkconfigurationpolicy.nmstate.io "hotswap-host1" deleted
nodenetworkconfigurationpolicy.nmstate.io "hotswap-host2" deleted
no hs- interfaces
no hs- interfaces
Error from server (NotFound): namespaces "hs-demo" not found
No resources found
```

Look at the output. Both nodes report no `hs-` interface, the namespace is not found and no policy is left.
<!-- ev: cleanup -->

## Next steps

- Read Red Hat's [hot swap limits](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-vm-nw-hot-swap-limitations_virt-hot-swap-vm-secondary-network). Only live migratable VMs can swap, only secondary networks swap, and a target network that is not valid still completes the migration and leaves the VM with no connectivity.
- Set the network that new VMs join with [project default network](../project-default-network/README.md).
- Move a VM between clusters with [cross-cluster live migration](../mtv-cross-cluster-live/README.md).

## Where these come from

- [Hot swapping a virtual machine secondary network (Red Hat OpenShift 5.0 docs)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-hot-swap-vm-secondary-network)
- [Hot swap limitations (Red Hat OpenShift 5.0 docs)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-vm-nw-hot-swap-limitations_virt-hot-swap-vm-secondary-network)
