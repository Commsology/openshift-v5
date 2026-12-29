# Set a default network for VMs in OpenShift Virtualization

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Set two namespace annotations so that VMs created in the OpenShift Virtualization 5.0 console join an isolated network, and see that `oc apply` ignores them.

Time: 45 minutes

By the end of this tutorial you will have:

- an isolated layer2 network in a project, with a second one next to it;
- the project annotations `kubevirt.io/default-network` and `kubevirt.io/allow-pod-network`;
- a VM created in the console that joined the network the annotation names, read from the VM;
- proof that the setting changes new VMs only, and that a VM created with `oc apply` does not read it;
- a clean-up that removes the project and everything in it.

![Inside the project default-net-demo, vm-plain and apply-vm are attached to the pod network. The VMs vm-default and vm-nopod, created in the web console, are attached to the layer2 network lab-net. The network alpha-net is also in the project and no VM uses it. The oc apply path leads to apply-vm.](images/project-default-network.drawio.svg)

[Download the diagram](images/project-default-network.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels are already there.

1. The two isolated layer2 networks `alpha-net` and `lab-net` are `NetworkAttachmentDefinition` resources in the project. The diagram shows `lab-net`, which two VMs use; no VM uses `alpha-net`.
2. The four VMs: `vm-plain` is created before the annotation, `vm-default` and `vm-nopod` in the console after it, and `apply-vm` with `oc apply`.

## Terms used in this page

- **Project default network**: the network a new VM joins when you do not choose one. Two annotations on the project (namespace) set it.
- **NAD**: `NetworkAttachmentDefinition`, a resource that describes a secondary network a VM can attach to.
- **Layer2 network**: an OVN-Kubernetes overlay network that connects the VMs in a project at layer 2. It has no uplink, so nothing on the node network can reach it.
- **Pod network**: the cluster's default network. A VM on it gets a pod IP address and can reach other pods.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- `jq` on your workstation.
- The OpenShift web console of your cluster open, signed in as a cluster administrator.
- The `centos-stream9` bootable volume in the `openshift-virtualization-os-images` project, which OpenShift Virtualization 5.0 provides.
- About 120 GiB of free space in the thin pool of the storage class that holds VM disks. Volumes are thin, so most of it stays unused.

The tutorial changes no cluster-wide setting. It creates only the project `default-net-demo`, and the clean-up step deletes it. The VMs never need to be reached from outside, so none of them has a login.

Run the commands from `tutorials/project-default-network`. Download the files for this tutorial from this page: [openshift-v5-project-default-network.tar.gz](../../openshift-v5-project-default-network.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Create the project and two isolated networks

Apply the manifest. It creates the project `default-net-demo` and two NADs, `alpha-net` and `lab-net`. Both are layer2 networks with no subnet. They sort in that order by name, so `alpha-net` is the first NAD in the project.

```sh
oc apply -f 01-namespace-networks.yaml
oc get net-attach-def -n default-net-demo
oc get namespace default-net-demo -o jsonpath='{.metadata.annotations}{"\n"}'
```

```text
NAME        AGE
alpha-net   1s
lab-net     0s
{...,"security.openshift.io/MinimallySufficientPodSecurityStandard":"restricted"}
```

Look at the output. Both NADs exist, and the project has no `kubevirt.io` annotation.

## Step 2: Create a VM in the console with no annotation

Create the first VM in the console. Every console VM in this tutorial uses the instance type **u1.small**. The type `u1.nano` fails because the CentOS Stream 9 preference requires 1536 MiB of memory.

1. In the console, select **Virtualization**, then **VirtualMachines**.
2. Set the project to `default-net-demo`. If it is not in the list, switch off **Show only projects with VirtualMachines**: a project with no VMs is hidden while that is on.
3. Select **Create**. A wizard with six steps opens: **Deployment details**, **Guest OS**, **Boot source**, **Compute resources**, **Customization** and **Review and create**.
4. In **Deployment details**, enter the name `vm-plain`. **Next** stays unavailable until the name is filled in.
5. In **Guest OS**, select **Other Linux**, then `centos.stream9`.
6. In **Boot source**, select the `centos-stream9` volume. The root disk is 30 GiB and the wizard has no size field.
7. In **Compute resources**, select the instance type `u1.small`.
8. In **Customization**, select the **Network** tab. With no annotation on the project, it lists one interface with the network `Pod networking` and the type `Masquerade`.
9. In **Review and create**, select **Create VirtualMachine**.

![Review page of the Create VirtualMachine wizard for vm-plain in project default-net-demo](images/vm-plain-review.png)

Wait until the VM status is **Running**.

```sh
oc wait vmi/vm-plain -n default-net-demo --for=jsonpath='{.status.phase}'=Running --timeout=15m
oc get vm vm-plain -n default-net-demo -o jsonpath='{.spec.template.spec.networks}{"\n"}'
```

```text
virtualmachineinstance.kubevirt.io/vm-plain condition met
[{"name":"default","pod":{}}]
```

Look at the `networks` list. With no annotation, the VM has one network named `default` of the type `pod`. This is the pod network.

## Step 3: Set the default network

Set `kubevirt.io/default-network` to `lab-net` on the project. Red Hat documents this annotation: it names the NAD that a new VM gets, and it affects only VMs created afterwards, as described in [Configure project-level default networks](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-vm-configuring-default-network-per-project.adoc). <!-- ev: annotations-documented -->

```sh
oc annotate namespace default-net-demo kubevirt.io/default-network=lab-net
oc get namespace default-net-demo -o jsonpath='{.metadata.annotations}{"\n"}'
oc get vm vm-plain -n default-net-demo -o jsonpath='{.spec.template.spec.networks}{"\n"}'
```

```text
namespace/default-net-demo annotated
{...,"kubevirt.io/default-network":"lab-net",...}
[{"name":"default","pod":{}}]
```

Look at the output. The project now carries the annotation, and `vm-plain` still has the `pod` network: a running VM is not changed.

## Step 4: Create a second VM in the console

Create the VM with the wizard from step 2, with the name `vm-default` in **Deployment details**: guest OS `centos.stream9`, the `centos-stream9` volume and the instance type `u1.small`. In **Customization**, select the **Network** tab before you continue. It lists one interface with the name `default`, the model `virtio`, the network `lab-net` and the type `Bridge`. In **Review and create**, select **Create VirtualMachine**.

![Network tab of the wizard for vm-default showing one interface named default with the virtio model, the lab-net network and the Bridge type](images/vm-default-network-tab.png)

```sh
oc wait vmi/vm-default -n default-net-demo --for=jsonpath='{.status.phase}'=Running --timeout=15m
oc get vm vm-default -n default-net-demo -o jsonpath='{.spec.template.spec.networks}{"\n"}'
oc get vm vm-default -n default-net-demo -o jsonpath='{.spec.template.spec.domain.devices.interfaces}{"\n"}'
```

```text
virtualmachineinstance.kubevirt.io/vm-default condition met
[{"multus":{"networkName":"lab-net"},"name":"default"}]
[{"bridge":{},"macAddress":"02:c2:16:dd:57:72","model":"virtio","name":"default"}]
```

Look at the output. The network is of the type `multus` with the `networkName` `lab-net`, not `pod`. The VM joined the network that the annotation names, and not `alpha-net`, the first NAD in the project.

## Step 5: Confirm that the VM is on the isolated network

The pod that runs the VM records each network it attached. Read that record for both VMs.

```sh
for vm in vm-plain vm-default; do
  echo "== $vm"
  oc get pod -n default-net-demo -l vm.kubevirt.io/name=$vm -o jsonpath='{.items[0].metadata.annotations.k8s\.v1\.cni\.cncf\.io/network-status}' | jq -r '.[].name'
done
```

```text
== vm-plain
ovn-kubernetes
== vm-default
ovn-kubernetes
default-net-demo/lab-net
```

Look at the names. `vm-plain` is attached to `ovn-kubernetes`, the cluster network. The launcher pod of `vm-default` lists `ovn-kubernetes` and `default-net-demo/lab-net`, because every pod keeps the cluster network. The VM spec has only the `lab-net` interface, so the guest has one network card, on `lab-net`.

## Step 6: Disallow the pod network

Set `kubevirt.io/allow-pod-network` to `false`. The pod network is then not offered when you add an interface in the console. Then create a third VM in the console.

```sh
oc annotate namespace default-net-demo kubevirt.io/allow-pod-network=false
oc get namespace default-net-demo -o jsonpath='{.metadata.annotations}{"\n"}'
```

```text
namespace/default-net-demo annotated
{...,"kubevirt.io/allow-pod-network":"false","kubevirt.io/default-network":"lab-net",...}
```

1. In the console, start the wizard as in step 2, with the name `vm-nopod` in **Deployment details**: guest OS `centos.stream9`, the `centos-stream9` volume and the instance type `u1.small`.
2. In **Customization**, select the **Network** tab. The interface `default` is on `lab-net`.
3. Select **Add network interface**. The dialog opens with `default-net-demo/alpha-net` already selected; open the **Network** list. It offers only `default-net-demo/alpha-net`. The pod network is not in the list, and `lab-net` is not in it because the VM already uses it.
4. Close the dialog. In **Review and create**, select **Create VirtualMachine**.

![Add network interface dialog with the Network list open, offering only default-net-demo/alpha-net and no pod network](images/vm-nopod-network-choices.png)

With `default-network` removed and `allow-pod-network` still `false`, the **Network** tab shows `alpha-net`, the first NAD in the project, as the network of the new VM. The VM `vm-nopod` in this step has `default-network` set, so it uses `lab-net`.

```sh
oc wait vmi/vm-nopod -n default-net-demo --for=jsonpath='{.status.phase}'=Running --timeout=15m
oc get vm vm-nopod -n default-net-demo -o jsonpath='{.spec.template.spec.networks}{"\n"}'
```

```text
virtualmachineinstance.kubevirt.io/vm-nopod condition met
[{"multus":{"networkName":"lab-net"},"name":"default"}]
```

Look at the output. The network is `lab-net`, and the VM has no pod network in its spec.

## Step 7: Apply a VM with no networks

Create a VM from a manifest that lists no network. `oc apply` sends the VM to the API server and does not use the console.

```sh
oc apply -f 02-apply-vm.yaml
oc wait vmi/apply-vm -n default-net-demo --for=jsonpath='{.status.phase}'=Running --timeout=15m
oc get vmi apply-vm -n default-net-demo -o jsonpath='{.spec.networks}{"\n"}'
```

```text
virtualmachine.kubevirt.io/apply-vm created
virtualmachineinstance.kubevirt.io/apply-vm condition met
[{"name":"default","pod":{}}]
```

Look at the `networks` list. The VM has the `pod` network, so the annotations had no effect on it: both annotations are set on the project, and `apply-vm` still got the pod network. The annotation names appear in the console plugin source code in the `kubevirt-ui` project and not in the KubeVirt source, which is where the API server and its webhooks come from. <!-- ev: console-only-source --> The annotations are a console setting. A manifest that omits `networks` gets the pod network, and a manifest that needs the isolated network names it.

## Step 8: Read the project's VMs side by side

List each VM with its network type, to see the three paths together.

```sh
oc get vmi -n default-net-demo -o 'custom-columns=NAME:.metadata.name,NETWORK:.spec.networks[0].multus.networkName,POD:.spec.networks[0].pod'
```

```text
NAME         NETWORK   POD
apply-vm     <none>    map[]
vm-default   lab-net   <none>
vm-nopod     lab-net   <none>
vm-plain     <none>    map[]
```

Look at the output. `vm-plain` and `apply-vm` show `map[]` in the `POD` column, which is the pod network, and `<none>` as the NAD name. `vm-default` and `vm-nopod` show `lab-net` and `<none>` in the `POD` column. The quotes around the argument keep zsh from treating `[0]` as a pattern.

## Clean-up

Delete the project. This removes the four VMs, their disks and both NADs. Then confirm that no volume remains and that no other namespace carries the annotations.

```sh
oc delete namespace default-net-demo --wait=true
oc get pv | grep default-net-demo
oc get namespace -o json | jq -r '.items[] | select(.metadata.annotations["kubevirt.io/default-network"] or .metadata.annotations["kubevirt.io/allow-pod-network"]) | .metadata.name'
```

```text
namespace "default-net-demo" deleted
```

Look at the output. The `grep` and the `jq` command print nothing.

## Next steps

- Read [Configure project-level default networks](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-vm-configuring-default-network-per-project.adoc) for the table of every combination, including the network a new interface gets on an existing VM.
- Read the [OVN-Kubernetes secondary network documentation](https://github.com/openshift/openshift-docs/tree/enterprise-5.0/networking) to attach VMs to a network with a subnet.

## Where these come from

- [Configure project-level default networks (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-vm-configuring-default-network-per-project.adoc)
- [OpenShift 5.0 networking documentation](https://github.com/openshift/openshift-docs/tree/enterprise-5.0/networking)
