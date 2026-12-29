# Migrate a VMware VM into a primary UDN with MTV 5.0

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Migrate two VMware vSphere VMs into an OpenShift 5.0 namespace that uses a primary user-defined network, and check which VM keeps its source IP address.

Time: 2 hours

Red Hat lists "Preconfigured user-defined network end points using MTV" as Technology Preview in the [OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#rn-ocp-release-notes-technology-preview-tables_release-notes). Red Hat does not support Technology Preview features under production service level agreements. <!-- ev: tech-preview-status -->

By the end of this tutorial you will have:

- a namespace with a layer 2 primary UDN that has persistent IP addresses
- a network map that sends a vSphere network to the primary UDN
- a plan with `preserveStaticIPs` set, and the changes MTV adds to the migrated VM
- the address that the UDN holds for a VM, read from an `IPAMClaim`
- a probe that shows a pod in the UDN reaches the guest and a pod outside the UDN does not
- a clean-up that removes every object the page created in vCenter and on the cluster

![Top to bottom: a VMware environment with vCenter and the VMs udn-static and udn-dynamic; the namespace openshift-mtv with the provider vcenter-udn, the maps and two cold plans; the namespace mtv-udn-demo, which holds the primary UDN udn-lab with the migrated VMs, the IPAMClaim and the probe pods; and the namespace mtv-udn-outside on the pod network. A probe pod inside the UDN reaches the VM udn-static. A probe pod in mtv-udn-outside gets a closed port.](images/mtv-primary-udn.drawio.svg)

[Download the diagram](images/mtv-primary-udn.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels were already there.

1. The two source VMs `udn-static` and `udn-dynamic` in vCenter, with the addresses 172.16.200.251 and 172.16.200.252 (step 3).
2. The provider `vcenter-udn` and the network and storage maps (step 4).
3. The plans `udn-static` and `udn-dynamic`, which differ only in `preserveStaticIPs` (steps 5 and 6).
4. The migrated VMs on the primary UDN `udn-lab` in `mtv-udn-demo` (steps 1 and 6).
5. The `IPAMClaim` that holds the address of each VM (step 7).
6. The probe pods `probe-udn-static`, `probe-udn-dynamic` and `probe-outside` (step 8).

## Terms used in this page

- **Migration Toolkit for Virtualization (MTV)**: the operator, based on the Forklift project, that copies VMs from another platform into OpenShift Virtualization.
- **User-defined network (UDN)**: an OVN-Kubernetes network that one namespace owns, with its own subnet. The `UserDefinedNetwork` resource creates it.
- **Primary UDN**: a UDN with `role: Primary`. It replaces the default pod network for every pod and VM in its namespace.
- **Layer 2 topology**: all VMs and pods on the network share one logical switch, so they reach each other directly inside the subnet.
- **Persistent IP addresses**: the setting `ipam.lifecycle: Persistent`. OVN-Kubernetes records each allocated address in an `IPAMClaim` and gives the same address back when the VM restarts or moves.
- **`IPAMClaim`**: the resource that holds the address allocated to one VM interface.
- **`l2bridge` binding**: the KubeVirt network binding that connects a VM to a primary UDN.
- **Preserve static IPs**: the plan field `preserveStaticIPs`. MTV reads the guest addresses that VMware Tools reports to vCenter, writes them into the migrated guest and, for a UDN, asks OVN-Kubernetes to allocate the same addresses.
- **Cold migration**: the source VM is powered off and its disks are copied once.

## Before you begin

You need:

- `oc` logged in to your single-node OpenShift 5.0 cluster as a cluster administrator, with MTV 5.0 installed in `openshift-mtv`.
- A macOS workstation with `govc`, `envsubst`, `openssl`, `ssh-keygen` and `hdiutil`. The cloud-init disk for each source VM is built with `hdiutil`.
- Network access from your workstation to the vCenter of the VMware environment, and a vCenter account that can create VMs in one folder.
- A route from the cluster's VPC to that VMware environment, as in the [MTV vSphere tutorial](../mtv-vsphere/README.md).
- About 20 GiB free in the `lvms-vg1` thin pool and 20 GiB in the vCenter datastore. The tutorial creates no IBM Cloud resources.

This page uses a provider with no VDDK image. A cold migration does not need VDDK, and the [VDDK tutorial](../mtv-vsphere-vddk/README.md) shows how that path works and why it needs `insecureSkipVerify` on the provider secret.

Set the connection values once. Replace each value in angle brackets with the one for your environment. The password stays in your shell and is never written to a file.

```sh
export GOVC_URL=<vcenter host name>
export GOVC_USERNAME=<vcenter user>
export GOVC_PASSWORD=<vcenter password>
export GOVC_INSECURE=1
export VCENTER_HOST=$GOVC_URL
export ESXI_HOSTS="<esxi host 1> <esxi host 2> <esxi host 3>"
export SOURCE_CIDR=172.16.200.0/24
export SOURCE_NET_PREFIX=172.16.200.
export SOURCE_PREFIX=24
export SOURCE_GATEWAY=172.16.200.1
export STATIC_IP=172.16.200.251
export DYNAMIC_IP=172.16.200.252
export WORK="$(mktemp -d)"
unset GOVC_RESOURCE_POOL GOVC_DATACENTER GOVC_FOLDER GOVC_NETWORK GOVC_CLUSTER
```

The `SOURCE_*` values describe the vCenter network that the source VMs use. The network map in `manifests/04-maps.yaml` names that network, so change the name there to yours. Its DHCP range is 172.16.200.10 to 172.16.200.250, so `STATIC_IP` and `DYNAMIC_IP` lie in the segment and outside the range. No VM in the vCenter inventory reported either address, but VMs without VMware Tools report none. Choose addresses that you know are free on your own segment. The `unset` line clears the `GOVC_*` values left by other work, because they make `govc vm.clone` look for a resource pool that does not exist in this environment. `SOURCE_NET_PREFIX` matches a `/24` only. `WORK` is a temporary folder for the SSH key and the cloud-init images; the clean-up step removes it.

The commands and manifests use the datacenter `IBMCloud`, the template `/IBMCloud/vm/perf-test/fedora-cloud-template`, the datastore `workload_share_v0gzt` and the network `perf-test-segment`. Replace each with yours.

Run the commands from `tutorials/mtv-primary-udn`. Download the files for this tutorial from this page: [openshift-v5-mtv-primary-udn.tar.gz](../../openshift-v5-mtv-primary-udn.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check the MTV setting and create the namespace and the UDN

MTV adds the static address request to a migrated VM only when the `ForkliftController` setting `controller_static_udn_ip_addresses` is `"true"` and the cluster runs OpenShift 4.20 or later. The upstream default is `false` ([Forklift settings reference](https://github.com/kubev2v/forklift/blob/main/docs/compatibility/forkliftcontroller-settings.md)). Read both values, then create the target namespace with the UDN label, a second namespace on the pod network, and the UDN. The UDN uses the subnet of the source segment, so a source address lies inside the UDN subnet.

```sh
oc get forkliftcontroller forklift-controller -n openshift-mtv -o jsonpath='{.spec.controller_static_udn_ip_addresses}{"\n"}'
oc set env deployment/forklift-controller -n openshift-mtv --list | grep -E 'FEATURE_STATIC_UDN_IP_ADDRESSES|OPENSHIFT_VERSION'
oc apply -f manifests/00-namespaces.yaml
envsubst '$SOURCE_CIDR' < manifests/01-udn.yaml | oc apply -f -
oc wait userdefinednetworks.k8s.ovn.org/udn-lab -n mtv-udn-demo --for=condition=NetworkCreated --timeout=2m
oc get net-attach-def -n mtv-udn-demo --show-labels
```

```text
true
OPENSHIFT_VERSION=5.0.1
FEATURE_STATIC_UDN_IP_ADDRESSES=true
namespace/mtv-udn-demo created
namespace/mtv-udn-outside created
userdefinednetwork.k8s.ovn.org/udn-lab created
userdefinednetwork.k8s.ovn.org/udn-lab condition met
NAME      AGE   LABELS
udn-lab   1s    k8s.ovn.org/user-defined-network=
```

Look at the output. The first command prints `true`, and the environment lists show `FEATURE_STATIC_UDN_IP_ADDRESSES=true` and an `OPENSHIFT_VERSION` of 4.20 or later. If the first command prints anything else, set the field with `oc patch forkliftcontroller forklift-controller -n openshift-mtv --type merge -p '{"spec":{"controller_static_udn_ip_addresses":"true"}}'` and set it back to its earlier value in the clean-up step. The last command lists one network attachment definition named `udn-lab` with the label `k8s.ovn.org/user-defined-network`. MTV finds the UDN by that label and by the `k8s.ovn.org/primary-user-defined-network` label on the namespace, as `DestinationHasUdnNetwork` in the [Forklift source](https://github.com/kubev2v/forklift/blob/main/pkg/apis/forklift/v1beta1/plan.go) shows.

## Step 2: Check that the UDN reaches vCenter and ESXi

Run a pod inside the UDN namespace. It resolves the vCenter and ESXi names, reports whether each address lies inside the UDN subnet, and opens the ports MTV uses: 443 on vCenter, and 443 and 902 on each ESXi host. The migration pods run in this namespace, so they take the same path. Red Hat documents that a vCenter address inside the UDN subnet makes the migration fail ([Planning your migration](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index)).

```sh
envsubst '$VCENTER_HOST $ESXI_HOSTS $SOURCE_NET_PREFIX' < manifests/02-netcheck.yaml | oc apply -f -
oc wait pod/netcheck -n mtv-udn-demo --for=jsonpath='{.status.phase}'=Succeeded --timeout=3m
oc logs netcheck -n mtv-udn-demo
oc get pod netcheck -n mtv-udn-demo -o jsonpath='{.metadata.annotations.k8s\.v1\.cni\.cncf\.io/network-status}{"\n"}'
oc delete pod netcheck -n mtv-udn-demo
```

```text
pod/netcheck created
pod/netcheck condition met
OUTSIDE vcenter.example.com 192.0.2.10
OPEN    vcenter.example.com:443
OUTSIDE esx000.example.com 10.194.19.5
OPEN    esx000.example.com:443
OPEN    esx000.example.com:902
OUTSIDE esx001.example.com 10.194.19.22
OPEN    esx001.example.com:443
OPEN    esx001.example.com:902
OUTSIDE esx002.example.com 10.194.19.33
OPEN    esx002.example.com:443
OPEN    esx002.example.com:902
[{
    "name": "ovn-kubernetes",
    "interface": "eth0",
    "ips": [
        "10.128.1.157"
    ],
    "mac": "0a:58:0a:80:01:9d",
    "dns": {}
},{
    "name": "ovn-kubernetes",
    "interface": "ovn-udn1",
    "ips": [
        "172.16.200.4"
    ],
    "mac": "0a:58:ac:10:c8:04",
    "default": true,
    "dns": {}
}]
pod "netcheck" deleted from mtv-udn-demo namespace
```

Look at the output. Every `where` line starts with `OUTSIDE`, and every port line starts with `OPEN`. An `INSIDE` line means that address lies in the UDN subnet and the migration fails. A `FAILED` line means the route or a firewall blocks the port. The network status lists two entries: `eth0` with an address from the cluster pod network (`10.128.x.x`), and `ovn-udn1` with an address inside `172.16.200.0/24`. The `ovn-udn1` entry is marked `default`, which shows the pod uses the UDN as its primary network.

## Step 3: Create the two source VMs in vCenter

Create a folder, build a cloud-init disk for each VM, and clone the Fedora cloud template twice, as `udn-static` and `udn-dynamic`. At first boot each guest installs VMware Tools, writes a 64 MiB file from a token, serves the file's checksum over HTTP on port 8080, and then switches its network connection from DHCP to a fixed address. VMware Tools reports that address to vCenter, and MTV reads it from there. You compute the expected checksum on your workstation before the VMs exist.

**Create the plans while both source VMs are running.** vCenter clears the guest address and guest network data of a VM when it powers off, so MTV finds no guest address for a powered-off VM and cannot preserve its static IP. <!-- ev: guest-data-cleared --> A cold migration powers the source VM off by itself, after the plan exists, so you do not power it off for the migration.

```sh
ssh-keygen -t ed25519 -N '' -f $WORK/udn-demo -q
export SSH_PUB_KEY="$(cat $WORK/udn-demo.pub)"
export PAYLOAD_TOKEN=udn-demo-token
EXPECTED=$(openssl enc -aes-256-ctr -md sha256 -pass pass:$PAYLOAD_TOKEN -nosalt < <(head -c 67108864 /dev/zero) 2>/dev/null | shasum -a 256 | cut -d' ' -f1)
echo "$EXPECTED"
govc folder.create /IBMCloud/vm/mtv-udn-tutorial
for pair in udn-static:$STATIC_IP udn-dynamic:$DYNAMIC_IP; do
  k=${pair%%:*}
  ip=${pair##*:}
  mkdir -p $WORK/cidata-$k
  VM_NAME=$k SOURCE_IP=$ip envsubst '$VM_NAME $SSH_PUB_KEY $PAYLOAD_TOKEN $SOURCE_IP $SOURCE_PREFIX $SOURCE_GATEWAY' < scripts/user-data.tpl > $WORK/cidata-$k/user-data
  VM_NAME=$k envsubst '$VM_NAME' < scripts/meta-data.tpl > $WORK/cidata-$k/meta-data
  hdiutil makehybrid -iso -joliet -default-volume-name cidata -o $WORK/cidata-$k.iso $WORK/cidata-$k >/dev/null
  govc datastore.upload -ds workload_share_v0gzt $WORK/cidata-$k.iso mtv-udn-tutorial/cidata-$k.iso
  govc vm.clone -vm /IBMCloud/vm/perf-test/fedora-cloud-template -folder /IBMCloud/vm/mtv-udn-tutorial -ds workload_share_v0gzt -on=false -c 2 -m 2048 $k
  govc device.cdrom.add -vm $k
  govc device.cdrom.insert -vm $k -device cdrom-3000 -ds workload_share_v0gzt mtv-udn-tutorial/cidata-$k.iso
  govc device.connect -vm $k cdrom-3000
done
govc vm.power -on udn-static udn-dynamic
govc vm.info udn-static udn-dynamic
```

```text
7c8d0a4bfc32c43ea82c212c030ac2604aeb89b76f732627bd9b8db81d5fab73
Powering on VirtualMachine:vm-4694... OK
Powering on VirtualMachine:vm-4695... OK
Name:           udn-static
  Path:         /IBMCloud/vm/mtv-udn-tutorial/udn-static
  UUID:         4206bc2c-f6ce-b530-1f4e-e7fee647a7f5
  Guest name:   Red Hat Fedora (64-bit)
  Memory:       2048MB
  CPU:          2 vCPU(s)
  Power state:  poweredOn
  Boot time:    2026-11-13 20:32:58 +0000 UTC
  IP address:   
  Host:         esx000.example.com
Name:           udn-dynamic
  Path:         /IBMCloud/vm/mtv-udn-tutorial/udn-dynamic
  UUID:         4206f8c9-014c-4edc-3b68-026af05f3340
  Guest name:   Red Hat Fedora (64-bit)
  Memory:       2048MB
  CPU:          2 vCPU(s)
  Power state:  poweredOn
  Boot time:    2026-11-13 20:32:59 +0000 UTC
  IP address:   
  Host:         esx001.example.com
```

Look at the output. The first line is the SHA-256 checksum to match later. Both VMs are `poweredOn`. The `IP address` field is empty until VMware Tools starts in the guest.

Wait until VMware Tools in each guest reports the fixed address, which takes about a minute after first boot. Then remove the CD drives, which are no longer needed after cloud-init has run. vCenter refuses to remove a CD drive from a powered-on VM and answers `The attempted operation cannot be performed in the current state (Powered on)`, so power both VMs off, remove the drives and power both on again. <!-- ev: device-remove-needs-off --> A brief power-off here is fine. What matters is that both VMs are running, with guest addresses reported, when you create the plans in step 5. The second loop waits for that.

```sh
for pair in udn-static:$STATIC_IP udn-dynamic:$DYNAMIC_IP; do
  k=${pair%%:*}
  ip=${pair##*:}
  until [ "$(govc object.collect -s /IBMCloud/vm/mtv-udn-tutorial/$k guest.ipAddress)" = "$ip" ]; do sleep 10; done
done
govc vm.power -off /IBMCloud/vm/mtv-udn-tutorial/udn-static /IBMCloud/vm/mtv-udn-tutorial/udn-dynamic
for k in udn-static udn-dynamic; do
  govc device.remove -vm /IBMCloud/vm/mtv-udn-tutorial/$k cdrom-3000
done
govc vm.power -on /IBMCloud/vm/mtv-udn-tutorial/udn-static /IBMCloud/vm/mtv-udn-tutorial/udn-dynamic
for pair in udn-static:$STATIC_IP udn-dynamic:$DYNAMIC_IP; do
  k=${pair%%:*}
  ip=${pair##*:}
  until [ "$(govc object.collect -s /IBMCloud/vm/mtv-udn-tutorial/$k guest.ipAddress)" = "$ip" ]; do sleep 10; done
done
govc vm.info /IBMCloud/vm/mtv-udn-tutorial/udn-static /IBMCloud/vm/mtv-udn-tutorial/udn-dynamic | grep -E "Name|Power state|IP address"
```

```text
Powering off VirtualMachine:vm-4694... OK
Powering off VirtualMachine:vm-4695... OK
Powering on VirtualMachine:vm-4694... OK
Powering on VirtualMachine:vm-4695... OK
Name:           udn-static
  Power state:  poweredOn
  IP address:   172.16.200.251
Name:           udn-dynamic
  Power state:  poweredOn
  IP address:   172.16.200.252
```

Look at the output. Both VMs are `poweredOn`, and the `IP address` of each equals its fixed address: `STATIC_IP` for `udn-static` and `DYNAMIC_IP` for `udn-dynamic`. The loops wait until the guest reports its fixed address.

## Step 4: Create the provider and the maps

Create the vCenter provider and the network and storage maps. The provider's secret holds the credentials, the vCenter certificate and `insecureSkipVerify`. The network map sends the source network to the destination type `pod`. In a namespace with a primary UDN, the type `pod` means the primary UDN: MTV builds the VM interface with the `l2bridge` binding, as the `mapNetworks` function in the [Forklift source](https://github.com/kubev2v/forklift/blob/main/pkg/controller/plan/adapter/vsphere/builder.go) shows. The storage map sends the datastore to `lvms-vg1`.

```sh
govc about.cert -show > $WORK/vcenter.pem
oc create secret generic vcenter-udn -n openshift-mtv --from-literal=user="$GOVC_USERNAME" --from-literal=password="$GOVC_PASSWORD" --from-literal=insecureSkipVerify=true --from-file=cacert=$WORK/vcenter.pem
envsubst '$VCENTER_HOST' < manifests/03-provider.yaml | oc apply -f -
oc apply -f manifests/04-maps.yaml
oc wait provider/vcenter-udn -n openshift-mtv --for=condition=Ready --timeout=5m
oc get provider,networkmap,storagemap -n openshift-mtv
```

```text
secret/vcenter-udn created
provider.forklift.konveyor.io/vcenter-udn created
networkmap.forklift.konveyor.io/udn-net created
storagemap.forklift.konveyor.io/udn-storage created
provider.forklift.konveyor.io/vcenter-udn condition met
NAME                                        TYPE        STATUS   READY   CONNECTED   INVENTORY   URL                                            AGE
provider.forklift.konveyor.io/host          openshift   Ready    True    True        True                                                       2d2h
provider.forklift.konveyor.io/vcenter-udn   vsphere     Ready    True    True        True        https://vcenter.example.com/sdk   4s

NAME                                      READY   AGE
networkmap.forklift.konveyor.io/udn-net   True    4s

NAME                                          READY   AGE
storagemap.forklift.konveyor.io/udn-storage   True    4s
```

Look at the output. The provider `vcenter-udn` is `Ready`, `Connected` and has an inventory. Both maps are `Ready`.

## Step 5: Create the two plans

Create the two plans while both source VMs are running. Both plans are cold migrations and differ in one field. The plan `udn-static` sets `preserveStaticIPs: true`. The plan `udn-dynamic` sets it to `false`. The field defaults to `true` in the MTV 5.0 plan definition, so a plan that omits it also preserves static IPs. <!-- ev: preserve-default --> Then list the conditions of each plan.

```sh
oc apply -f manifests/05-plans.yaml
oc wait plan/udn-static plan/udn-dynamic -n openshift-mtv --for=condition=Ready --timeout=15m
for p in udn-static udn-dynamic; do
  echo "== $p"
  oc get plan/$p -n openshift-mtv -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.category}{"\n"}{end}'
done
```

```text
plan.forklift.konveyor.io/udn-static created
plan.forklift.konveyor.io/udn-dynamic created
plan.forklift.konveyor.io/udn-static condition met
plan.forklift.konveyor.io/udn-dynamic condition met
== udn-static
Ready	True	Required
== udn-dynamic
Ready	True	Required
```

Look at the output. With the source VMs running, each plan had the single condition `Ready` with the status `True`, and no row has the category `Critical`. <!-- ev: plans-ready-running --> If a source VM is powered off, the plan `udn-static` also shows the conditions `VMMissingGuestIPs` and `VMIpNotMatchingUdnSubnet`, both with the category `Warn`. `VMMissingGuestIPs` means vCenter holds no guest address for a vNIC, and `VMIpNotMatchingUdnSubnet` means MTV has no guest address inside the UDN subnet. With either condition present, the migrated VM gets a new address from the UDN and no address request. <!-- ev: needs-guest-ips --> Both names come from `validation.go` in the [Forklift source](https://github.com/kubev2v/forklift/blob/main/pkg/controller/plan/validation.go). A row named `UnsupportedUserDefinedNetwork` means the UDN uses the layer 3 topology, which MTV does not support.

## Step 6: Run both migrations

Start both migrations and wait for them to finish. MTV powers each source VM off as the migration starts. Reading disks without VDDK is slow, so both run at the same time; each took about 25 minutes.

```sh
oc apply -f manifests/06-migrations.yaml
oc wait migration/udn-static migration/udn-dynamic -n openshift-mtv --for=condition=Succeeded --timeout=90m
oc get vm,pvc -n mtv-udn-demo
```

```text
NAME                                     AGE   STATUS     READY
virtualmachine.kubevirt.io/udn-dynamic   1s    Starting   False
virtualmachine.kubevirt.io/udn-static    6s    Running    True

NAME                                                         STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
persistentvolumeclaim/udn-dynamic-udn-dynamic-disk-0-lswpf   Bound    pvc-aaadb52e-285d-4eeb-a304-7be5cebdc694   5Gi        RWO            lvms-vg1       <unset>                 25m
persistentvolumeclaim/udn-static-udn-static-disk-0-rq8v8     Bound    pvc-c47a1bde-e9ed-4255-b6dc-a3a7d968cc9c   5Gi        RWO            lvms-vg1       <unset>                 25m
```

Look at the output. Both migrations report `Succeeded`. The VMs `udn-static` and `udn-dynamic` and one PVC each exist in `mtv-udn-demo`, in storage class `lvms-vg1`. A VM that shows `Starting` with `READY` `False` right after the migration finishes, as `udn-dynamic` did here, reaches `Running` shortly after.

## Step 7: Read the network of the migrated VMs

Wait until each guest agent reports in, then read the interface that MTV wrote into each VM and the address request on the VM template.

```sh
oc wait vmi/udn-static vmi/udn-dynamic -n mtv-udn-demo --for=condition=AgentConnected --timeout=10m
for v in udn-static udn-dynamic; do
  echo "== $v"
  oc get vm/$v -n mtv-udn-demo -o jsonpath='{.spec.template.spec.domain.devices.interfaces}{"\n"}'
  oc get vm/$v -n mtv-udn-demo -o jsonpath='{.spec.template.metadata.annotations.network\.kubevirt\.io/addresses}{"\n"}'
done
```

```text
== udn-static
[{"binding":{"name":"l2bridge"},"macAddress":"00:50:56:86:ff:cd","model":"virtio","name":"net-0"}]
{"net-0":["172.16.200.251"]}
== udn-dynamic
[{"binding":{"name":"l2bridge"},"macAddress":"00:50:56:86:88:85","model":"virtio","name":"net-0"}]
```

Read the addresses and MAC addresses that the VMIs report. A VMI lists the IPv6 link-local address as well as the IPv4 address, and the first entry can be the IPv6 one, so the command reads the `ipAddresses` list.

```sh
oc get vmi -n mtv-udn-demo -o custom-columns='NAME:.metadata.name,IPS:.status.interfaces[0].ipAddresses,MAC:.status.interfaces[0].mac'
```

```text
NAME          IPS                                         MAC
udn-dynamic   [172.16.200.15 fe80::250:56ff:fe86:8885]    00:50:56:86:88:85
udn-static    [172.16.200.251 fe80::250:56ff:fe86:ffcd]   00:50:56:86:ff:cd
```

Read the address that the UDN holds in each `IPAMClaim`, then the MAC address of the source VM in vCenter.

```sh
oc get ipamclaims.k8s.cni.cncf.io -n mtv-udn-demo -o custom-columns=NAME:.metadata.name,IPS:.status.ips
govc device.info -vm /IBMCloud/vm/mtv-udn-tutorial/udn-static ethernet-0 | grep -i "MAC Address"
echo "$STATIC_IP"
```

```text
NAME                IPS
udn-dynamic.net-0   [172.16.200.15/24]
udn-static.net-0    [172.16.200.251/24]
  MAC Address:      00:50:56:86:ff:cd
172.16.200.251
```

Look at the outputs. Each interface has the binding `l2bridge`. For `udn-static` the annotation `network.kubevirt.io/addresses` holds a map from the interface name to `STATIC_IP`, and `udn-dynamic` has no annotation. Compare three values for `udn-static` with `STATIC_IP`: the 172.16.200.x entry in the `IPS` column of its VMI, the `IPS` column of its `IPAMClaim`, and the annotation. Compare its `MAC` column with the MAC address that vCenter reports. <!-- ev: static-ip-kept --> On `udn-static` the annotation, the `IPAMClaim`, the VMI address and the MAC address all matched the source values. The `IPAMClaim` of `udn-dynamic` holds a new address from the UDN, which differs from `DYNAMIC_IP` and can differ from one run to the next. <!-- ev: dynamic-new-address --> The guest of `udn-dynamic` keeps the fixed address `DYNAMIC_IP` in its own network profile, so the address the UDN allocated is not one the guest uses.

## Step 8: Check reachability from inside and from outside the UDN

Delete any probe pods that already exist, because `oc apply` leaves an existing pod unchanged and its log is stale. Run a pod in the UDN namespace that asks each guest's web server for its checksum file. The address of each guest is the IPv4 address in the `ipAddresses` list of its VMI. Then run a pod in the namespace `mtv-udn-outside`, on the default pod network, against the address of `udn-static`. The outside pod first opens a port on the Kubernetes API service as a control, so the result for the second address comes from the network and not from a broken probe. A pod in a primary UDN namespace and a pod outside it do not share a network, and a VM on a primary UDN cannot be reached with `virtctl ssh` ([OpenShift Virtualization guide](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index)), so the probes use plain TCP.

```sh
oc delete pod -n mtv-udn-demo probe-udn-static probe-udn-dynamic --ignore-not-found
oc delete pod -n mtv-udn-outside probe-outside --ignore-not-found
for v in udn-static udn-dynamic; do
  export VM_NAME=$v
  export VM_IP=$(oc get vmi/$v -n mtv-udn-demo -o jsonpath='{range .status.interfaces[0].ipAddresses[*]}{@}{"\n"}{end}' | grep -m1 "^$SOURCE_NET_PREFIX")
  envsubst '$VM_NAME $VM_IP' < manifests/07-probe-inside.yaml | oc apply -f -
  oc wait pod/probe-$v -n mtv-udn-demo --for=jsonpath='{.status.phase}'=Succeeded --timeout=2m
  oc logs probe-$v -n mtv-udn-demo
done
echo "$EXPECTED"
export VM_IP=$STATIC_IP
envsubst '$VM_IP' < manifests/08-probe-outside.yaml | oc apply -f -
oc wait pod/probe-outside -n mtv-udn-outside --for=jsonpath='{.status.phase}'=Succeeded --timeout=2m
oc logs probe-outside -n mtv-udn-outside
```

```text
pod/probe-udn-static created
pod/probe-udn-static condition met
HTTP/1.0 200 OK
Server: SimpleHTTP/0.6 Python/3.14.0
Date: Fri, 13 Nov 2026 21:03:25 GMT
Content-type: application/octet-stream
Content-Length: 87
Last-Modified: Fri, 13 Nov 2026 20:33:27 GMT

7c8d0a4bfc32c43ea82c212c030ac2604aeb89b76f732627bd9b8db81d5fab73  /var/tmp/payload.bin
REACHED 172.16.200.251:8080
pod/probe-udn-dynamic created
pod/probe-udn-dynamic condition met
UNREACHABLE 172.16.200.15:8080
7c8d0a4bfc32c43ea82c212c030ac2604aeb89b76f732627bd9b8db81d5fab73
pod/probe-outside created
pod/probe-outside condition met
OPEN   kubernetes.default.svc:443
CLOSED 172.16.200.251:8080
```

Look at the output. The probe for `udn-static` prints an HTTP response that ends with the checksum line, followed by `REACHED` and `STATIC_IP:8080`. Compare that checksum with the value from `echo "$EXPECTED"`: they were equal, so the data survived the migration. <!-- ev: inside-probe --> The probe for `udn-dynamic` prints `UNREACHABLE`: this is the expected result of turning preservation off for a guest with a static configuration. The UDN allocated the guest a new address, the guest keeps answering only at its own fixed address `DYNAMIC_IP`, and that address is not the one the UDN allocated. <!-- ev: dynamic-unreachable -->

The outside probe prints `OPEN` for `kubernetes.default.svc:443` and `CLOSED` for `STATIC_IP:8080`. The `CLOSED` line shows that the UDN subnet is not routed from the default pod network. It does not by itself prove that the UDN isolates the guest: a pod on the default network also timed out against every other address in `172.16.200.0/24`, including an address in the segment's DHCP range that no migrated VM uses. The `OPEN` line shows that the probe itself works. <!-- ev: outside-probe -->

## Clean-up

Delete the migrations, plans, maps and provider in `openshift-mtv`, the conversion records MTV leaves there, both namespaces (the UDN, the migrated VMs and their disks go with `mtv-udn-demo`), and the folder with both source VMs and their disk images in vCenter. Then check that nothing is left. If you changed `controller_static_udn_ip_addresses` in step 1, set it back to its earlier value.

```sh
oc delete -f manifests/06-migrations.yaml --ignore-not-found
oc delete -f manifests/05-plans.yaml --ignore-not-found
oc delete -f manifests/04-maps.yaml --ignore-not-found
oc delete provider/vcenter-udn secret/vcenter-udn -n openshift-mtv --ignore-not-found
for o in $(oc get conversion,pod,secret -n openshift-mtv -o name | grep -E '/udn-'); do oc delete $o -n openshift-mtv; done
oc delete namespace mtv-udn-demo mtv-udn-outside --wait=true
govc datastore.rm -ds workload_share_v0gzt mtv-udn-tutorial/cidata-udn-static.iso
govc datastore.rm -ds workload_share_v0gzt mtv-udn-tutorial/cidata-udn-dynamic.iso
govc datastore.rm -ds workload_share_v0gzt mtv-udn-tutorial
govc object.destroy /IBMCloud/vm/mtv-udn-tutorial
rm -r "$WORK"
oc get plan,provider,networkmap,storagemap,migration,conversion -n openshift-mtv
oc get userdefinednetworks.k8s.ovn.org,ipamclaims.k8s.cni.cncf.io -A
oc get pv | grep -c mtv-udn-demo
govc find /IBMCloud/vm -name 'udn-*' | wc -l
govc datastore.ls -ds workload_share_v0gzt | grep -ci udn
unset WORK GOVC_USERNAME GOVC_PASSWORD PAYLOAD_TOKEN EXPECTED SSH_PUB_KEY ESXI_HOSTS VCENTER_HOST VM_NAME VM_IP
```

```text
migration.forklift.konveyor.io "udn-static" deleted from openshift-mtv namespace
migration.forklift.konveyor.io "udn-dynamic" deleted from openshift-mtv namespace
plan.forklift.konveyor.io "udn-static" deleted from openshift-mtv namespace
plan.forklift.konveyor.io "udn-dynamic" deleted from openshift-mtv namespace
networkmap.forklift.konveyor.io "udn-net" deleted from openshift-mtv namespace
storagemap.forklift.konveyor.io "udn-storage" deleted from openshift-mtv namespace
provider.forklift.konveyor.io "vcenter-udn" deleted from openshift-mtv namespace
secret "vcenter-udn" deleted from openshift-mtv namespace
conversion.forklift.konveyor.io "udn-dynamic-vm-4695-bnjw8" deleted from openshift-mtv namespace
conversion.forklift.konveyor.io "udn-static-vm-4694-mxgmx" deleted from openshift-mtv namespace
namespace "mtv-udn-demo" deleted
namespace "mtv-udn-outside" deleted
destroying Folder:group-v4693... OK
NAME                                 TYPE        STATUS   READY   CONNECTED   INVENTORY   URL   AGE
provider.forklift.konveyor.io/host   openshift   Ready    True    True        True              2d3h
No resources found
0
0
0
```

Look at the output. Only the provider `host` remains in `openshift-mtv`, no UDN or `IPAMClaim` is listed, and the three counts are `0`.

## Next steps

- Read the [Migration Toolkit for Virtualization documentation](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0) for the per-network `networkIPMode` field, which sets `preserve`, `dhcp` or `none` for each source network.
- Read [Connecting a virtual machine to a primary user-defined network](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index) for the cluster-scoped `ClusterUserDefinedNetwork`, which shares one primary network between namespaces.
- Run the [project default network tutorial](../project-default-network/README.md) to see how the console picks a network for a new VM in a namespace without a primary UDN.

## Where these come from

- [OpenShift 5.0 release notes: Technology Preview tables (Red Hat)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#rn-ocp-release-notes-technology-preview-tables_release-notes)
- [Forklift settings reference (upstream)](https://github.com/kubev2v/forklift/blob/main/docs/compatibility/forkliftcontroller-settings.md)
- [Forklift plan.go (upstream source)](https://github.com/kubev2v/forklift/blob/main/pkg/apis/forklift/v1beta1/plan.go)
- [Forklift vSphere builder.go (upstream source)](https://github.com/kubev2v/forklift/blob/main/pkg/controller/plan/adapter/vsphere/builder.go)
- [Forklift validation.go (upstream source)](https://github.com/kubev2v/forklift/blob/main/pkg/controller/plan/validation.go)
- [MTV 5.0 planning guide (Red Hat)](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index)
- [MTV 5.0 documentation (Red Hat)](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0)
- [OpenShift Virtualization guide, 5.0 (Red Hat)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index)
