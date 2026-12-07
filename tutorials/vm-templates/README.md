# Create VMs from native templates in OpenShift Virtualization

<!-- evidence: blocked reason="virt-template-controller 0.2.2 in OpenShift Virtualization 5.0.0 never finishes a VirtualMachineTemplateRequest: VirtualMachineSnapshotContent is not cached (2 runs, 2026-11-12)" -->

Turn a customised VM into a VirtualMachineTemplate in OpenShift Virtualization 5.0, then create two VMs from it with different names, CPU and memory.

Time: 30 minutes

By the end of this tutorial you will have:

- a `VirtualMachineTemplate` made from a stopped VM with a `VirtualMachineTemplateRequest`;
- two parameters on the template, a VM name and an instance type;
- two VMs created from the template with `virtctl template process`, with different names, CPU and memory, both carrying the customisation of the source VM;
- a cluster with everything this tutorial created removed.

![Namespace openshift-cnv holds the virt-template components that were already installed. Namespace vm-templates-demo holds the new stopped VM source-vm. A VirtualMachineTemplateRequest names source-vm and builds the VirtualMachineTemplate centos-marked. Processing the template creates the VMs web-1, with the default instance type, and web-2, with instance type u1.medium.](images/vm-templates.drawio.svg)

[Download the diagram](images/vm-templates.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The VM `source-vm`, with a marker file in its guest, stopped before the template is made (steps 2 and 3).
2. The `VirtualMachineTemplateRequest` `make-centos-template`, which names the source VM (step 4).
3. The `VirtualMachineTemplate` `centos-marked`, which gets the parameters `NAME` and `INSTANCETYPE` (steps 4 and 5).
4. The VM `web-1`, created with the default instance type (step 6).
5. The VM `web-2`, created with the instance type `u1.medium` (step 6).

## Terms used in this page

- **VirtualMachineTemplate**: a resource in the `template.kubevirt.io` API group. It holds a VM definition with `${PARAMETER}` placeholders and a list of parameters. It is not the same as the older `Template` resource of OpenShift.
- **VirtualMachineTemplateRequest**: a resource that asks the cluster to build a `VirtualMachineTemplate` from an existing VM.
- **Parameter**: a named value in a template. Processing the template replaces each `${NAME}` placeholder with the parameter's value.
- **Instance type**: a cluster resource that sets the CPU and memory of a VM. This page changes CPU and memory by naming a different instance type.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- `virtctl` 1.9 or later on your workstation. If `virtctl version --client` fails, download it from the cluster: in the console, select the question mark icon, then **Command line tools**, then the `virtctl` link for your system.
- `envsubst`, `ssh` and `ssh-keygen` on your workstation.
- A storage class with VolumeSnapshot support. `lvms-vg1` has it.
- About 130 GiB of free space in the `lvms-vg1` thin pool: three 30 GiB VM disks and the template's copy of the source disk. Volumes are thin, so most of it stays unused.

**Steps 4 to 8 are untested.** On OpenShift Virtualization 5.0.0, with `virt-template-controller` 0.2.2, the `VirtualMachineTemplateRequest` in step 4 never finished, because the controller could not find the `VirtualMachineSnapshotContent` it needs in its cache. Steps 4 to 8 have no captured output, so they say what to check and not what you will see.

Native templates need no feature gate. A template is made only from a VM that has been started at least once, and the docs ask for the VM to be stopped. The source VM is not generalised: its SSH key stays in the template and in every VM made from it. The template processes values as text, so an integer field such as the number of CPU cores cannot hold a placeholder. This page changes CPU and memory through an instance type instead.

<!-- ev: template-limits -->

Run the commands from `tutorials/vm-templates`. Download the files for this tutorial from this page: [openshift-v5-vm-templates.tar.gz](../../openshift-v5-vm-templates.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check the template components

Check that the three template components run in `openshift-cnv` and that the cluster serves both template resources.

```sh
oc get deployment -n openshift-cnv | grep virt-template
oc api-resources --api-group=template.kubevirt.io
```

```text
virt-template-apiserver                       1/1     1            1           21h
virt-template-controller                      1/1     1            1           21h
virt-template-validator                       1/1     1            1           21h
NAME                             SHORTNAMES   APIVERSION                     NAMESPACED   KIND
virtualmachinetemplaterequests   vmtr,vmtrs   template.kubevirt.io/v1beta1   true         VirtualMachineTemplateRequest
virtualmachinetemplates          vmt,vmts     template.kubevirt.io/v1beta1   true         VirtualMachineTemplate
```

Look at the output. Three `virt-template-` deployments show `1/1`, and the list has `virtualmachinetemplaterequests` and `virtualmachinetemplates`.

## Step 2: Create the source VM

Create an SSH key, load it into the manifest and apply. The manifest creates the namespace `vm-templates-demo` and a CentOS Stream 9 VM named `source-vm`. Its root disk is cloned from the `centos-stream9` golden image and is 30 GiB. The login user is `cloud-user`. The VM takes its CPU and memory from the `u1.small` instance type.

```sh
ssh-keygen -t ed25519 -N '' -f ~/.ssh/vm-templates-demo
export SSH_PUB_KEY="$(cat ~/.ssh/vm-templates-demo.pub)"
envsubst < 01-vm.yaml | oc apply -f -
oc wait vm/source-vm -n vm-templates-demo --for=condition=Ready --timeout=15m
```

```text
namespace/vm-templates-demo created
virtualmachine.kubevirt.io/source-vm created
virtualmachine.kubevirt.io/source-vm condition met
```

## Step 3: Customise the VM and stop it

Write a marker file in the guest, then stop the VM. The first loop waits up to two minutes for the guest's SSH service, which starts after the VM reports ready. `virtctl` prints harmless warnings about post-quantum key exchange and known hosts; ignore them.

```sh
vmssh() { virtctl ssh -n vm-templates-demo -i ~/.ssh/vm-templates-demo -l cloud-user -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$2" "vm/$1"; }
for i in $(seq 1 12); do vmssh source-vm true >/dev/null 2>&1 && break; sleep 10; done
vmssh source-vm 'echo "built from source-vm" | sudo tee /etc/template-marker && sync'
virtctl stop source-vm -n vm-templates-demo
oc wait vm/source-vm -n vm-templates-demo --for=condition=Ready=false --timeout=5m
oc get vm source-vm -n vm-templates-demo
```

```text
built from source-vm
VM source-vm was scheduled to stop
virtualmachine.kubevirt.io/source-vm condition met
NAME        AGE    STATUS     READY
source-vm   101s   Stopping   False
```

Look at the output. The `STATUS` column shows `Stopping` while the VM shuts down. Run `oc get vm source-vm -n vm-templates-demo` again to check that it reaches `Stopped`.

## Step 4: Make the template

Apply a `VirtualMachineTemplateRequest` that names the source VM. The request creates a template named `centos-marked` in the same namespace. Then list the template and the storage in the namespace.

```sh
oc apply -f 02-template-request.yaml
oc wait vmtr/make-centos-template -n vm-templates-demo --for=condition=Ready --timeout=10m
oc get vmt,volumesnapshot,datavolume -n vm-templates-demo
```

<!-- output: pending -->

Check the output: the template `centos-marked` exists, and the source VM stays stopped.

## Step 5: Add parameters to the template

The request copies the VM as it was, so the template has no parameters. Merge in two parameters: a required `NAME` for the VM name, and `INSTANCETYPE`, which defaults to `u1.small`. The patch replaces the VM name and the instance type name with placeholders.

```sh
oc patch vmt centos-marked -n vm-templates-demo --type merge --patch-file 03-template-parameters.yaml
virtctl template process centos-marked -n vm-templates-demo --print-params
```

<!-- output: pending -->

Check the output: `NAME` is required and `INSTANCETYPE` has the default `u1.small`.

## Step 6: Create two VMs from the template

Create `web-1` with the default instance type, and `web-2` with `u1.medium`. The `--create` flag creates the VM on the cluster. Setting the run strategy to `Always` starts both VMs, and the last command waits for them.

```sh
virtctl template process centos-marked -n vm-templates-demo -p NAME=web-1 --create
virtctl template process centos-marked -n vm-templates-demo -p NAME=web-2 -p INSTANCETYPE=u1.medium --create
oc patch vm web-1 -n vm-templates-demo --type merge -p '{"spec":{"runStrategy":"Always"}}'
oc patch vm web-2 -n vm-templates-demo --type merge -p '{"spec":{"runStrategy":"Always"}}'
oc wait vm/web-1 vm/web-2 -n vm-templates-demo --for=condition=Ready --timeout=15m
oc get vm,vmi -n vm-templates-demo
```

<!-- output: pending -->

Check the output: `source-vm` is `Stopped`, and `web-1` and `web-2` are `Running`.

## Step 7: Check that both VMs carry the customisation

Read the marker file and the CPU and memory in each guest.

```sh
for vm in web-1 web-2; do
  for i in $(seq 1 12); do vmssh $vm true >/dev/null 2>&1 && break; sleep 10; done
  echo "== $vm"; vmssh $vm 'cat /etc/template-marker; nproc; free -m | sed -n 2p'
done
```

<!-- output: pending -->

Check the output: both VMs print `built from source-vm`, and the CPU and memory of `web-1` and `web-2` match the instance types `u1.small` and `u1.medium`.

## Step 8: View the template in the console

Open the web console of your cluster and sign in. Select **Virtualization**, then **Templates**, then the project `vm-templates-demo`.

<!-- screenshot: pending: Templates list in project vm-templates-demo, showing centos-marked -->

Check that the template `centos-marked` appears in the list.

<!-- screenshot: pending: Details page of centos-marked -->

## Clean-up

Delete the namespace. It holds the three VMs, the template, the request and the template's stored disk copy. Remove the SSH key from your workstation.

```sh
oc delete namespace vm-templates-demo --wait=true
rm -f ~/.ssh/vm-templates-demo ~/.ssh/vm-templates-demo.pub
unset SSH_PUB_KEY
unset -f vmssh
oc get pv | grep vm-templates-demo
oc get volumesnapshotcontent | grep vm-templates-demo
```

```text
namespace "vm-templates-demo" deleted
No resources found
```

Look at the output. The `grep` commands find nothing.

## Next steps

- Read [Create virtual machines from native VM templates](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/creating_vm/virt-create-vms-from-native-vm-templates.adoc) for server-side and local processing, parameter files, and generated parameters.
- Convert an existing OpenShift `Template` with `virtctl template convert`; the source must hold exactly one VM. See [Convert an existing template](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-convert-template-to-vm-template.adoc).

## Where these come from

- [Create virtual machines from native VM templates (OpenShift 5.0)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/creating_vm/virt-create-vms-from-native-vm-templates.adoc)
- [Convert an existing template (OpenShift 5.0)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-convert-template-to-vm-template.adoc)
