# Build a bridge on a found NIC with an NMState policy

<!-- evidence: executed where=sno-v5b date=2026-11-13 -->

Write one NMState policy that finds the VM NIC by its subnet gateway, builds a Linux bridge on it, fails safely when nothing matches, and removes the bridge.

Time: 30 minutes

By the end of this tutorial you will have:

- a read of a node's interfaces and routes from its `NodeNetworkState`;
- one policy that finds the VM NIC by its subnet gateway and builds a Linux bridge on it, with no interface name written in the policy;
- a dry run that shows the resolved desired state without changing the node;
- a policy whose match finds nothing, which changes nothing on the node;
- a cleanup policy that removes the bridge and returns the NIC to DHCP.

![Inside your cluster, the policy vm-bridge-template captures the VM NIC on a node and builds the Linux bridge br-tmpl with that NIC as its port. The enactment records the result. The management NIC stays a port of the Open vSwitch bridge br-ex.](images/nmstate-templating.drawio.svg)

[Download the diagram](images/nmstate-templating.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels are already there.

1. The `NodeNetworkConfigurationPolicy` (NNCP) `vm-bridge-template` captures the VM NIC by the gateway of its subnet.
2. The `NodeNetworkConfigurationEnactment` (NNCE) records what the policy did on the node.
3. The Linux bridge `br-tmpl` has the captured NIC as its port.

## Terms used in this page

- **NMState**: a network configuration tool. The Kubernetes NMState Operator runs it on each node and reports each node's network state as a Kubernetes object ([Red Hat: Kubernetes NMState](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/kubernetes_nmstate/k8s-nmstate-updating-node-network-config)).
- **NNCP**: `NodeNetworkConfigurationPolicy`. The cluster-wide object that states the network configuration wanted on a set of nodes.
- **NNCE**: `NodeNetworkConfigurationEnactment`. One object per node and policy. It records what the policy did on that node and whether it worked.
- **NNS**: `NodeNetworkState`. One object per node. It holds the node's current interfaces, routes and DNS settings.
- **Capture**: a named expression in `spec.capture` of an NNCP. It selects part of the node's current network state. The desired state reads it with `{{ capture.<name>... }}`.
- **NMPolicy**: the expression language NMState uses for captures. A capture can filter with `==` and `!=`, follow a path, and chain steps with `|` ([NMPolicy](https://github.com/nmstate/nmpolicy)).
- **Technology Preview**: a Red Hat support level. Red Hat does not support these features under production service level agreements and does not recommend them for production ([Red Hat: example policy configurations that use dynamic matching and templating](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/kubernetes_nmstate/k8s-nmstate-updating-node-network-config#virt-example-dynamic-matching-templating_k8s-nmstate-updating-node-network-config)).
- **Linux bridge**: a software switch in the node's kernel. A NIC that is a port of the bridge passes its frames to the bridge.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator. Set `KUBECONFIG` to the path of your kubeconfig file.
<!-- ev: tp-status -->
- The Kubernetes NMState Operator installed, with an `nmstate` instance. Applying policies that use dynamic matching and templating is a Technology Preview feature in OpenShift 5.0 ([Red Hat: example policy configurations that use dynamic matching and templating](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/kubernetes_nmstate/k8s-nmstate-updating-node-network-config#virt-example-dynamic-matching-templating_k8s-nmstate-updating-node-network-config)). The Red Hat guides for 4.21 and 4.22 carry the same Technology Preview notice, so the feature is not new in 5.0.
- A node with a NIC that is not used for cluster management, on its own VM subnet. In the captured output that is the second NIC. The first NIC carries the management network and is a port of the Open vSwitch bridge `br-ex`. Do not change it: the node, the API and the console depend on it.
- `jq` and `python3` on your workstation.

Run the commands from `tutorials/nmstate-templating`. Download the files for this tutorial from this page: [openshift-v5-nmstate-templating.tar.gz](../../openshift-v5-nmstate-templating.tar.gz). Unpack it and run the commands from the folder it makes.

The policies name gateways as example values from the captured output. `<VM_GATEWAY>` is the gateway of your VM subnet: the `next-hop-address` of the VM NIC's default route in step 1. `<MGMT_GATEWAY>` is the gateway of the management network, the `next-hop-address` of the default route through `br-ex`. `<OTHER_GATEWAY>` is an address that no route of the node uses. Before step 2, replace the gateway in `manifests/01-policy-vm-bridge.yaml` with `<VM_GATEWAY>` and the gateway in `manifests/02-policy-no-match.yaml` with `<OTHER_GATEWAY>`. The captured output shows the values 10.243.140.1, 10.243.128.1 and 10.243.141.1.

## Step 1: Show the interfaces and routes of the node

The policy finds the VM NIC from the node's routes, so start with what the node reports. Set `NODE` to the node name, then list its Ethernet interfaces and its default routes.

```sh
NODE=$(oc get nodes -o jsonpath='{.items[0].metadata.name}')
oc get nns "$NODE" -o json | jq -r '.status.currentState.interfaces[] | select(.type=="ethernet") | [.name, .["mac-address"], .driver, (.controller // "none"), (.ipv4.address[0].ip // "none")] | @tsv'
oc get nns "$NODE" -o json | jq -r '.status.currentState.routes.running[] | select(.destination=="0.0.0.0/0") | [.["next-hop-address"], .["next-hop-interface"], .metric] | @tsv'
```

The first command prints one line for each Ethernet interface with its name, MAC address, driver, controller and IPv4 address. The second prints one line for each default route with its gateway, interface and metric.

```text
enp173s0np0	02:00:13:BA:E0:A2	ionic	br-ex	none
enp174s0np0	02:00:01:D9:50:44	ionic	none	10.243.140.4
10.243.128.1	br-ex	48
10.243.140.1	enp174s0np0	102
```

The metric of the VM NIC's default route varies; the metrics seen were 100 and 102. Read the output for these three facts:

- The management NIC has `br-ex` in the controller column and no IPv4 address. Its default route leaves through `br-ex`.
- The VM NIC has no controller and takes its address from DHCP on the VM subnet. Its default route has the VM subnet gateway as next hop.
- Both NICs use the same driver, so the driver cannot tell them apart. The gateway can.

## Step 2: Dry-run the templated policy

The policy in `manifests/01-policy-vm-bridge.yaml` has three captures:

- `vm-gw` selects the route whose next hop is `<VM_GATEWAY>`, the gateway of the VM subnet.
- `vm-iface` selects the interfaces whose name is the interface of that route.
- `vm-nic` keeps only an interface of type `ethernet`.

The desired state is a Linux bridge `br-tmpl` with IPv4 and IPv6 disabled and one port, `{{ capture.vm-nic.interfaces.0.name }}`. Nothing in the policy names an interface.

<!-- ev: vlan-empty -->
The port entry carries an empty `vlan: {}`. Without it, NMState applies a default VLAN filter that the ionic NIC does not report back. The verification then fails with `VerificationError: ... br-tmpl.interface.bridge.port[0].vlan.trunk-tags desire '[2..4094]', current '[]'` and the policy rolls back.

The script `scripts/dry-run.sh` copies the node's current state into the NMState handler pod on that node, resolves the captures there with `nmstatectl policy`, prints the result and removes its two temporary files. It does not create or change a Kubernetes resource and does not change the node.

```sh
./scripts/dry-run.sh manifests/01-policy-vm-bridge.yaml
```

The output is the desired state with the captured name filled in.

```text
interfaces:
- name: br-tmpl
  description: Linux bridge on the NIC found by the capture
  type: linux-bridge
  state: up
  ipv4:
    enabled: false
  ipv6:
    enabled: false
  bridge:
    options:
      stp:
        enabled: false
    port:
    - name: enp174s0np0
      vlan: {}
```

<!-- ev: capture-by-gateway -->
The port name is the VM NIC from Step 1. Now run the same policy with `<MGMT_GATEWAY>`, the gateway of the management subnet, to see what the `vm-nic` filter does with the management NIC.

```sh
./scripts/dry-run.sh manifests/01-policy-vm-bridge.yaml <MGMT_GATEWAY>
```

The command ends with an error that names the capture `capture.vm-iface | interfaces.type=="ethernet"` and says it found no interface of type `ethernet`.

```text
NmstateError: PolicyError: interface with 'type=ethernet' not found
| capture.vm-iface | interfaces.type=="ethernet"
| ..............................^
command terminated with exit code 1
```

<!-- ev: mgmt-gateway-nothing -->
The management gateway route leaves through `br-ex`, which is an Open vSwitch bridge, not an Ethernet port. The filter in `vm-nic` removes it, so a policy aimed at the management network resolves to nothing and stops. Run this check once for any new template before you apply it.

## Step 3: Apply the policy

Create the policy and wait for it to report success.

```sh
oc apply -f manifests/01-policy-vm-bridge.yaml
oc wait nncp/vm-bridge-template --for=condition=Available --timeout=120s
```

The policy took about 10 to 15 seconds to reach `Available`. The first command prints `nodenetworkconfigurationpolicy.nmstate.io/vm-bridge-template created`. The second prints the same name followed by `condition met`.

```text
nodenetworkconfigurationpolicy.nmstate.io/vm-bridge-template created
nodenetworkconfigurationpolicy.nmstate.io/vm-bridge-template condition met
```

## Step 4: Check the enactment and the node state

The NNCE for the node records what the policy did there. Its name is the node name, a dot and the policy name. Then read the node state: the bridge must exist with the VM NIC as its port, and the management NIC must be unchanged.

```sh
oc get nnce
oc get nns "$NODE" -o json | jq '.status.currentState.interfaces[] | select(.name=="br-tmpl" or .controller=="br-tmpl") | {name, type, state, controller, bridge: .bridge.port}'
oc get nns "$NODE" -o json | jq -r '.status.currentState.interfaces[] | select(.name=="br-ex" and .type=="ovs-interface") | .ipv4.address[0].ip'
```

The first command shows one enactment with the status `Available`. The second prints the bridge `br-tmpl` and the VM NIC with `controller` set to `br-tmpl`. The third prints the management address of the node, which is unchanged.

```text
NAME                                                        STATUS      STATUS AGE   REASON
sno-v5b-host1.sno-v5b.ibmcloud.private.vm-bridge-template   Available   1s           SuccessfullyConfigured
{
  "name": "br-tmpl",
  "type": "linux-bridge",
  "state": "up",
  "controller": null,
  "bridge": [
    {
      "name": "enp174s0np0",
      "stp-hairpin-mode": false,
      "stp-path-cost": 100,
      "stp-priority": 32
    }
  ]
}
{
  "name": "enp174s0np0",
  "type": "ethernet",
  "state": "up",
  "controller": "br-tmpl",
  "bridge": null
}
10.243.128.17
```

<!-- ev: join-removes-ipv4 -->
The VM NIC lost its IPv4 address when it became a port, so the second default route from Step 1, with metric 102, is gone. The management default route through `br-ex` stays. A network attachment definition of type `bridge` can now attach VMs to `br-tmpl`.

<!-- ev: no-degraded -->
The policy stayed `Available` with `Degraded` set to `False` when read 5 and 15 minutes after it became `Available`.

## Step 5: Apply a policy whose match finds nothing

A match fails when the node has no route to the gateway the policy names. `manifests/02-policy-no-match.yaml` is the same policy with the gateway `<OTHER_GATEWAY>`, which this node does not use. Apply it and read the enactment.

```sh
oc apply -f manifests/02-policy-no-match.yaml
oc wait nncp/vm-bridge-no-match --for=condition=Degraded --timeout=120s
oc get nnce
oc get nnce "$NODE.vm-bridge-no-match" -o jsonpath='{.status.conditions[?(@.type=="Failing")].message}{"\n"}'
oc get nns "$NODE" -o json | jq '[.status.currentState.interfaces[] | select(.name=="br-nomatch")] | length'
```

The policy reports `Degraded`. The enactment shows `Failing`. Its message begins with rollback wording and ends with the error `PolicyError: route with 'next-hop-address=<OTHER_GATEWAY>' not found`. The last command prints `0`: no `br-nomatch` bridge exists, and the VM NIC and the bridge from Step 3 are unchanged.

<!-- ev: no-match-degraded -->
The policy stays `Degraded` with the reason `FailedToConfigure` until you delete it in the next step.

```text
nodenetworkconfigurationpolicy.nmstate.io/vm-bridge-no-match created
nodenetworkconfigurationpolicy.nmstate.io/vm-bridge-no-match condition met
NAME                                                        STATUS      STATUS AGE   REASON
sno-v5b-host1.sno-v5b.ibmcloud.private.vm-bridge-no-match   Failing     1s           FailedToConfigure
sno-v5b-host1.sno-v5b.ibmcloud.private.vm-bridge-template   Available   5m37s        SuccessfullyConfigured
failure generating desiredState and capturedStates: failed calling nmstatectl rollback: , [2026-11-13T19:16:09Z INFO  nmstatectl] Nmstate version: 2.2.60
NmstateError: PolicyError: route with 'next-hop-address=10.243.141.1' not found
| routes.running.next-hop-address=="10.243.141.1"
| .......^
: failed to execute nmstatectl policy --current /tmp/currentState336218647 --json --output-captured /tmp/capturedState1458472003 /tmp/policy3115928590: exit status 1
0
```

The capture fails before NMState changes anything on the node, so a failed match leaves the node as it was.

## Step 6: Remove the bridge with a cleanup policy

Deleting a policy does not undo it. The interfaces it created stay on the node until a policy sets them absent. Delete the two policies from the earlier steps first, so they do not compete with the cleanup. Then apply `manifests/03-policy-cleanup.yaml`.

The cleanup policy cannot find the NIC by gateway, because the route no longer names it. It captures the interface whose controller is `br-tmpl`, sets the bridge `absent`, and sets that NIC back to DHCP, the way Step 1 showed it.

```sh
oc delete nncp vm-bridge-template vm-bridge-no-match
oc apply -f manifests/03-policy-cleanup.yaml
oc wait nncp/vm-bridge-cleanup --for=condition=Available --timeout=120s
for i in $(seq 1 12); do
  oc get nns "$NODE" -o json | jq -e '.status.currentState.interfaces[] | select(.name=="br-tmpl")' >/dev/null || break
  sleep 5
done
oc get nns "$NODE" -o json | jq -r '.status.currentState.interfaces[] | select(.type=="ethernet") | [.name, (.controller // "none"), (.ipv4.address[0].ip // "none")] | @tsv'
oc get nns "$NODE" -o json | jq '[.status.currentState.interfaces[] | select(.name=="br-tmpl")] | length'
```

The node state is updated a few seconds after the policy reports `Available`, so the loop waits until `br-tmpl` is gone from it before the Ethernet list is read.

<!-- ev: cleanup-restores-dhcp -->
The Ethernet list shows the management NIC with controller `br-ex`, and the VM NIC with no controller and a DHCP address on the VM subnet, as in Step 1. The VM NIC's default route returns through `<VM_GATEWAY>`; its metric can differ from the value in Step 1. The last command prints `0`.

```text
enp173s0np0	br-ex	none
enp174s0np0	none	10.243.140.4
0
```

Delete the cleanup policy and check that no policy remains.

```sh
oc delete nncp vm-bridge-cleanup
oc get nncp
```

The second command prints `No resources found`.

```text
nodenetworkconfigurationpolicy.nmstate.io "vm-bridge-cleanup" deleted
No resources found
```

## Next steps

The cleanup in Step 6 leaves the cluster as it was before Step 3. The enactments go with their policies.

Where to go next:

- The policy has no node name in it. It selects nodes by the worker role label, so a second node on the same VM subnet resolves the same gateway to its own interface name and gets the same bridge. Run `NODE=<name> ./scripts/dry-run.sh manifests/01-policy-vm-bridge.yaml` for that node to see the name it resolves.
- Other properties a capture can filter on are the MAC address and the PCI address, with the same `interfaces.<field>=="value"` form. Red Hat shows a capture that copies the static IP address and routes of a NIC to the bridge in [Example: Linux bridge interface node network configuration policy to inherit static IP address from the NIC attached to the bridge](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/kubernetes_nmstate/k8s-nmstate-updating-node-network-config#virt-example-dynamic-matching-templating_k8s-nmstate-updating-node-network-config).
- Read the [NMPolicy project](https://github.com/nmstate/nmpolicy) for the full expression syntax.

## Where these come from

- [Kubernetes NMState: updating node network configuration (Red Hat OpenShift 5.0 docs)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/kubernetes_nmstate/k8s-nmstate-updating-node-network-config)
- [Example policy configurations that use dynamic matching and templating (Red Hat OpenShift 5.0 docs)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/kubernetes_nmstate/k8s-nmstate-updating-node-network-config#virt-example-dynamic-matching-templating_k8s-nmstate-updating-node-network-config)
- [NMPolicy project](https://github.com/nmstate/nmpolicy)
