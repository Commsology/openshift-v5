# Move OpenShift Virtualization VMs to machine type 9.8.0

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Find VMs on deprecated machine types in OpenShift Virtualization 5.0, move one by hand and one with Red Hat's bulk Job, time the restart and roll back.

Time: 1 hour

By the end of this tutorial you will have:

- a list of the machine type of every VM, with the VMs on a deprecated type found;
- one VM moved to the new machine type by hand, with its restart-required state read;
- the VM restarted, its downtime timed, and the guest compared before and after;
- the VM rolled back to its old machine type;
- several VMs moved at once with the `kubevirt-api-lifecycle-automation` Job;
- a cluster with everything the tutorial created removed again.

![In the namespace mt-demo, the VM mt-one is moved from machine type pc-q35-rhel8.6.0 to pc-q35-rhel9.8.0 by an oc patch and a restart, and then rolled back. The VM mt-two is moved from 8.6.0 to 9.8.0 by the Red Hat Job kubevirt-api-lifecycle-automation, which patches the VM and then restarts it. The Job runs in its own project and selects VMs with the label mt-demo-group=bulk.](images/vm-machine-type.drawio.svg)

[Download the diagram](images/vm-machine-type.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The VM `mt-one` is moved by hand in steps 4 and 5, and rolled back in step 6.
2. The VM `mt-two` is moved by the bulk Job in step 7. Both VMs start on `pc-q35-rhel8.6.0` (step 2).
3. The Job `kubevirt-api-lifecycle-automation` runs in its own project with a `cluster-admin` role binding, and selects VMs by the label `mt-demo-group=bulk` (step 7).

## Terms used in this page

- **Machine type**: the virtual hardware layout QEMU presents to the guest, such as `pc-q35-rhel8.6.0`. The name carries the RHEL release that defined the layout. A VM keeps its type until you change it. It is set in `spec.template.spec.domain.machine.type`.
- **Deprecated machine type**: in OpenShift Virtualization 5.0, `pc-q35-rhel7.x.0` and `pc-q35-rhel8.x.0`. Red Hat has deprecated them since 4.13 and will remove them in a future release. [Virtualization release notes 5.0](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-deprecated_virt-5-0-release-notes)
- **VMI**: a `VirtualMachineInstance`, the running copy of a VM. A restart creates a new VMI with a new UID.
- **RestartRequired**: a condition on a VM that tells you the VM spec differs from the running VMI.
- **`kubevirt-api-lifecycle-automation`**: the Red Hat tool that updates the machine type of many VMs. It runs as a Kubernetes Job. [Update multiple virtual machines](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/managing-vms)

## Before you begin

You need:

- `oc` logged in to the cluster as a cluster administrator. Point `KUBECONFIG` at the kubeconfig file for the cluster.
- `virtctl` 1.9 or later on your workstation. If `virtctl version --client` fails, download it from the cluster: in the console, select the question mark icon, then **Command line tools**, then the `virtctl` link for your system.
- `envsubst`, `jq`, `ssh` and `ssh-keygen` on your workstation.
- A working folder of your choice for the tutorial's SSH key. The tutorial reads its path from `MT_DIR`, so it does not touch `~/.ssh`.
- About 60 GiB of free space in the storage that backs the VM disks. Volumes are thin, so most of it stays unused.
- Pull access to `registry.redhat.io` from the cluster, for the bulk Job image in step 7.
- The files for this tutorial, in the folder `tutorials/vm-machine-type`. Download them from this page as [openshift-v5-vm-machine-type.tar.gz](../../openshift-v5-vm-machine-type.tar.gz), unpack it, and run the commands from the folder it makes.

The tutorial creates two throwaway VMs in the namespace `mt-demo`. It changes no existing VM and no cluster setting. Step 7 adds a project and a `cluster-admin` role binding for the bulk Job, and the clean-up step removes both.

<!-- ev: deprecation-notice -->
Red Hat's text says that a machine type change needs a restart and does not name the release that removes the old types. Plan the restart as downtime for each VM.

Set the two variables, then run every command from `tutorials/vm-machine-type`. Replace the two values in angle brackets with your own paths.

```sh
export KUBECONFIG=<path to the kubeconfig file>
export MT_DIR=<path to your working folder>
mkdir -p "$MT_DIR"
```

## Step 1: Find VMs on deprecated machine types

A VM that was created on an older release, or imported by the Migration Toolkit for Virtualization, can carry a deprecated type. Read the type that each VM is set to, then the type that new VMs get by default, then the types the node can run.

```sh
oc get vm -A -o custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.template.spec.domain.machine.type
oc get kubevirt kubevirt-kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.configuration.architectureConfiguration.amd64.machineType}{"\n"}'
oc get nodes -o json | jq -r '.items[0].metadata.labels | keys[] | select(startswith("machine-type.node.kubevirt.io/pc-q35"))'
```

```text
NAMESPACE   NAME       TYPE
vm-test     vm-test1   pc-q35-rhel9.8.0
pc-q35-rhel9.8.0
machine-type.node.kubevirt.io/pc-q35-rhel7.6.0
machine-type.node.kubevirt.io/pc-q35-rhel8.0.0
machine-type.node.kubevirt.io/pc-q35-rhel8.1.0
machine-type.node.kubevirt.io/pc-q35-rhel8.2.0
machine-type.node.kubevirt.io/pc-q35-rhel8.3.0
machine-type.node.kubevirt.io/pc-q35-rhel8.4.0
machine-type.node.kubevirt.io/pc-q35-rhel8.5.0
machine-type.node.kubevirt.io/pc-q35-rhel8.6.0
machine-type.node.kubevirt.io/pc-q35-rhel9.0.0
machine-type.node.kubevirt.io/pc-q35-rhel9.2.0
machine-type.node.kubevirt.io/pc-q35-rhel9.4.0
machine-type.node.kubevirt.io/pc-q35-rhel9.6.0
machine-type.node.kubevirt.io/pc-q35-rhel9.8.0
```

Look at the `TYPE` column. Any value that starts with `pc-q35-rhel7` or `pc-q35-rhel8` is deprecated. The second command prints the default for new VMs, and the third lists the types the node supports. A VM with an empty `TYPE` was created without one and runs on the default. No VM status condition or event flags a deprecated type, so this `TYPE` column is the only check.
<!-- ev: no-status-flag -->

## Step 2: Create two throwaway VMs on an old type

Create an SSH key in `$MT_DIR` and apply the manifest. It creates the namespace `mt-demo` and two CentOS Stream 9 VMs. `mt-one` is moved by hand in steps 4 to 6. `mt-two` is moved by the bulk Job in step 7. Both set `machine.type` to `pc-q35-rhel8.6.0`, so the tutorial does not depend on any existing VM. Each VM also carries a `mt-demo-group` label on the VM object itself: `manual` on `mt-one` and `bulk` on `mt-two`. Step 7 selects on it.

```sh
ssh-keygen -t ed25519 -N '' -f "$MT_DIR/mt-demo"
export SSH_PUB_KEY="$(cat "$MT_DIR/mt-demo.pub")"
envsubst < manifests/01-vms.yaml | oc apply -f -
oc wait vm/mt-one vm/mt-two -n mt-demo --for=condition=Ready --timeout=15m
oc get vm -n mt-demo -o custom-columns=NAME:.metadata.name,TYPE:.spec.template.spec.domain.machine.type
oc get vmi -n mt-demo -o custom-columns=NAME:.metadata.name,TYPE:.status.machine.type
```

```text
namespace/mt-demo created
virtualmachine.kubevirt.io/mt-one created
virtualmachine.kubevirt.io/mt-two created
virtualmachine.kubevirt.io/mt-one condition met
virtualmachine.kubevirt.io/mt-two condition met
NAME     TYPE
mt-one   pc-q35-rhel8.6.0
mt-two   pc-q35-rhel8.6.0
NAME     TYPE
mt-one   pc-q35-rhel8.6.0
mt-two   pc-q35-rhel8.6.0
```

Look at the output. The VM spec and the running VMI both show `pc-q35-rhel8.6.0` for both VMs. The wait took about 6 minutes, because each VM first copies a 30 GiB volume from the CentOS Stream 9 image and then boots.

## Step 3: Record the guest before the move

Write a file into the guest and record its checksum. The helper script prints the guest's boot time, BIOS version, PCI device count, a checksum of the PCI vendor and device list, the network interface names and the first 16 characters of the data checksum. The PCI and BIOS lines show the virtual hardware the guest sees. The `sync` command puts the file on disk before the restart.

```sh
for i in $(seq 1 12); do virtctl ssh -n mt-demo -i "$MT_DIR/mt-demo" -l cloud-user -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c true vm/mt-one >/dev/null 2>&1 && break; sleep 10; done
virtctl ssh -n mt-demo -i "$MT_DIR/mt-demo" -l cloud-user -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c 'head -c 1048576 /dev/urandom | base64 | sudo tee /var/lib/mt-data.txt >/dev/null; sync' vm/mt-one 2>/dev/null
VMI_UID=$(oc get vmi mt-one -n mt-demo -o jsonpath='{.metadata.uid}')
echo "vmi: $VMI_UID"
scripts/guest-state.sh mt-one
```

```text
vmi: ce8eab72-4b49-4002-89d1-f16ea0b35e02
boot: 2026-11-13 13:18:47
bios: 1.16.3-5.el9
pci_devices: 21
pci_list_md5: c097872ab388
nics: eth0
data: 16b153b53cf11b66
```

Look at the output. Note every line. Steps 5 and 6 compare against them. The `product_version` string in the guest's firmware tables reads `5.0.0` and is not the machine type, so it cannot show the type.

## Step 4: Change the machine type of the running VM

Set the type on the VM. The patch changes only the VM spec. The running VMI keeps its old type until it restarts, so the guest sees no change yet.

```sh
oc patch vm mt-one -n mt-demo --type=merge -p '{"spec":{"template":{"spec":{"domain":{"machine":{"type":"pc-q35-rhel9.8.0"}}}}}}'
oc get vm mt-one -n mt-demo -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
oc get vmi mt-one -n mt-demo -o jsonpath='{.status.machine.type}{"\n"}'
```

```text
virtualmachine.kubevirt.io/mt-one patched
Ready=True
DataVolumesReady=True
LiveMigratable=False
StorageLiveMigratable=True
AgentConnected=True
RestartRequired=True
pc-q35-rhel8.6.0
```

Look at the conditions. A `RestartRequired` condition with the status `True` tells you the VM spec differs from the running VMI. `RestartRequired` appears at once and stays until the VM restarts. The VMI line still shows `pc-q35-rhel8.6.0`.
<!-- ev: restart-required -->

## Step 5: Restart the VM and check the guest

Restart the VM with the timing script. It records the seconds from the restart request until SSH answers in the new guest. That is the downtime of the move. Then compare the VMI, the guest and the data with step 3.

```sh
scripts/restart-and-time.sh mt-one
oc get vmi mt-one -n mt-demo -o jsonpath='{.status.machine.type}{"\n"}'
echo "old vmi: $VMI_UID  new vmi: $(oc get vmi mt-one -n mt-demo -o jsonpath='{.metadata.uid}')"
scripts/guest-state.sh mt-one
oc get vm mt-one -n mt-demo -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
```

```text
downtime_seconds: 25
pc-q35-rhel9.8.0
old vmi: ce8eab72-4b49-4002-89d1-f16ea0b35e02  new vmi: 02d4b81e-81db-44fe-a4ed-c97bc2050533
boot: 2026-11-13 13:20:40
bios: 1.16.3-5.el9
pci_devices: 21
pci_list_md5: c097872ab388
nics: eth0
data: 16b153b53cf11b66
Ready=False
DataVolumesReady=True
LiveMigratable=False
StorageLiveMigratable=True
AgentConnected=True
```

Look at the output. The VMI shows `pc-q35-rhel9.8.0` and has a new UID. The `boot` line is later than in step 3, the `data` checksum is identical, and `RestartRequired` is gone. The downtime was 25 seconds.
<!-- ev: downtime -->
<!-- ev: restart-required-clears -->

The guest saw no change in its virtual hardware: the same PCI device count (21), the same PCI vendor and device list, the same BIOS version (`1.16.3-5.el9`) and the same interface name (`eth0`) on `pc-q35-rhel8.6.0` and on `pc-q35-rhel9.8.0`.
<!-- ev: guest-unchanged -->

The timing script stops at the first SSH answer. The `Ready` condition stays `False` for about one minute longer, because the readiness probe in the manifest waits 30 seconds before its first check and then needs the guest agent to answer. Anything that waits for `Ready` waits longer than the downtime the script prints.

The interface name is `eth0` in both runs because the CentOS Stream 9 image boots with `net.ifnames=0`. A guest that uses predictable interface names, such as `enp1s0`, can get a different name when the PCI layout changes. A guest that configures a network interface by name stops working if the name changed. Check the `nics` line for any other guest image.

## Step 6: Roll the VM back

Set the old type again and restart. The node still supports `pc-q35-rhel8.6.0`, and the 5.0 release notes deprecate the type without removing it. A rollback works only while the node supports the old type.

```sh
oc patch vm mt-one -n mt-demo --type=merge -p '{"spec":{"template":{"spec":{"domain":{"machine":{"type":"pc-q35-rhel8.6.0"}}}}}}'
scripts/restart-and-time.sh mt-one
oc get vmi mt-one -n mt-demo -o jsonpath='{.status.machine.type}{"\n"}'
scripts/guest-state.sh mt-one
```

```text
virtualmachine.kubevirt.io/mt-one patched
downtime_seconds: 26
pc-q35-rhel8.6.0
boot: 2026-11-13 13:21:07
bios: 1.16.3-5.el9
pci_devices: 21
pci_list_md5: c097872ab388
nics: eth0
data: 16b153b53cf11b66
```

Look at the output. The VMI shows `pc-q35-rhel8.6.0` again, and the `data` checksum is still identical. The downtime was 26 seconds.
<!-- ev: rollback -->

## Step 7: Move several VMs with Red Hat's bulk Job

The `kubevirt-api-lifecycle-automation` Job finds VMs whose machine type matches a glob and updates them. Create the project, the service account and its `cluster-admin` binding, as Red Hat's procedure does. Read the image from the OpenShift Virtualization CSV. Then run the Job against the namespace `mt-demo` and the label `mt-demo-group=bulk`. `LABEL_SELECTOR` matches the labels on the VirtualMachine object itself, not the labels in its template, so the Job targets `mt-two` and not `mt-one`.
<!-- ev: label-selector -->

```sh
oc adm new-project kubevirt-api-lifecycle-automation
oc create sa kubevirt-api-lifecycle-automation -n kubevirt-api-lifecycle-automation
oc create clusterrolebinding kubevirt-api-lifecycle-automation --clusterrole=cluster-admin --serviceaccount=kubevirt-api-lifecycle-automation:kubevirt-api-lifecycle-automation
export LIFECYCLE_IMAGE=$(oc get csv -n openshift-cnv -l operators.coreos.com/kubevirt-hyperconverged.openshift-cnv -o json | jq -r '.items[0].spec.relatedImages[] | select(.name|test(".*kubevirt-api-lifecycle-automation.*")) | .image')
envsubst < manifests/02-bulk-job.yaml | oc apply -f -
oc wait job/kubevirt-api-lifecycle-automation -n kubevirt-api-lifecycle-automation --for=condition=Complete --timeout=10m
oc logs job/kubevirt-api-lifecycle-automation -n kubevirt-api-lifecycle-automation
until [ "$(oc get vmi mt-two -n mt-demo -o jsonpath='{.status.machine.type}' 2>/dev/null)" = pc-q35-rhel9.8.0 ]; do sleep 5; done
oc wait vmi/mt-two -n mt-demo --for=condition=Ready --timeout=10m
oc get vm -n mt-demo -o custom-columns=NAME:.metadata.name,TYPE:.spec.template.spec.domain.machine.type
oc get vmi -n mt-demo -o custom-columns=NAME:.metadata.name,TYPE:.status.machine.type
```

```text
Created project kubevirt-api-lifecycle-automation
serviceaccount/kubevirt-api-lifecycle-automation created
clusterrolebinding.rbac.authorization.k8s.io/kubevirt-api-lifecycle-automation created
job.batch/kubevirt-api-lifecycle-automation created
job.batch/kubevirt-api-lifecycle-automation condition met
{"component":"machine-type-updater","level":"info","msg":"Starting machine-type-updater",...}
{"component":"machine-type-updater","kind":"VirtualMachine","level":"info","msg":"Updating machine type for vm","name":"mt-two","namespace":"mt-demo",...}
{"component":"machine-type-updater","kind":"VirtualMachine","level":"info","msg":"Patched machine type for vm successfully","name":"mt-two","namespace":"mt-demo",...}
{"component":"machine-type-updater","kind":"VirtualMachine","level":"info","msg":"Restarting VM to apply new machine type","name":"mt-two","namespace":"mt-demo",...}
{"component":"machine-type-updater","level":"info","msg":"Shutting down machine-type-updater",...}
virtualmachineinstance.kubevirt.io/mt-two condition met
NAME     TYPE
mt-one   pc-q35-rhel8.6.0
mt-two   pc-q35-rhel9.8.0
NAME     TYPE
mt-one   pc-q35-rhel8.6.0
mt-two   pc-q35-rhel9.8.0
```

Look at the output. The Job log names the VMs it changed. The line `Restarting VM to apply new machine type` for `mt-two` is the reliable sign that the Job acted. A log with only `Starting machine-type-updater` and `Shutting down machine-type-updater` and no VM lines means the selector matched no VM. The Job writes the cluster default type, `pc-q35-rhel9.8.0`. It patches the VM first and then restarts it, so `RestartRequired` shows briefly.
<!-- ev: job-default-restart -->
Waiting for the `Ready` condition alone is not reliable, because the VM can still report `Ready` before the restart begins. `mt-two` shows `pc-q35-rhel9.8.0` in both the VM spec and the VMI, because the manifest sets `RESTART_REQUIRED` to `true`. `mt-one` is still on `pc-q35-rhel8.6.0`, because its label does not match.

## Clean-up

Delete the namespace with the VMs and their volumes, then the Job's project and role binding. Remove the SSH key from `$MT_DIR`. Then confirm that no volume or cluster role binding from the tutorial is left, and that no other VM changed type.

```sh
oc delete namespace mt-demo --wait=true
oc delete clusterrolebinding kubevirt-api-lifecycle-automation
oc delete project kubevirt-api-lifecycle-automation --wait=true
rm -f "$MT_DIR/mt-demo" "$MT_DIR/mt-demo.pub"
unset SSH_PUB_KEY VMI_UID LIFECYCLE_IMAGE MT_DIR
oc get pv | grep mt-demo
oc get clusterrolebinding kubevirt-api-lifecycle-automation
oc get vm -A -o custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,TYPE:.spec.template.spec.domain.machine.type
```

```text
Error from server (NotFound): clusterrolebindings.rbac.authorization.k8s.io "kubevirt-api-lifecycle-automation" not found
NAMESPACE   NAME       TYPE
vm-test     vm-test1   pc-q35-rhel9.8.0
```

Look at the output. The `grep` finds nothing, the role binding is not found, and the only VM listed was already on `pc-q35-rhel9.8.0` before the tutorial.

## Next steps

- Read the [OpenShift Virtualization 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-deprecated_virt-5-0-release-notes) for the deprecation notice.
- Read [Update multiple virtual machines](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/managing-vms) for the bulk Job.
- Avoid a restart for moves between nodes or clusters with live migration: [cross-cluster live migration](../mtv-cross-cluster-live/README.md).

## Where these come from

- Red Hat: OpenShift Virtualization 5.0 release notes, deprecated features: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-deprecated_virt-5-0-release-notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-deprecated_virt-5-0-release-notes)
- Red Hat: Managing VMs, Update multiple virtual machines: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/managing-vms](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/managing-vms)
