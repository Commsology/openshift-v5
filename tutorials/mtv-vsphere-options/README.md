# Use MTV 5.0 plan options to migrate vSphere VMs to OpenShift

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Use MTV 5.0 plan options on vSphere VMs: LUKS keys, excluded disks, deep inspection, access modes, node selectors, resume after failure and nesting.

Time: 3 hours

By the end of this tutorial you will have:

- a guest OS filter that you tested against the VMs of a vSphere provider in the plan wizard
- a deep inspection result that tells whether MTV can read the guest file systems of a VM
- a migrated VM with a LUKS-encrypted disk, opened with a stored secret named in the plan
- a migration that leaves one disk of a VM out
- volumes whose access mode comes from the storage map, and the access mode the file storage class cannot copy into
- a migrated VM with nested virtualization turned off
- a warm migration whose convertor pods run on labelled nodes
- a warm migration resumed at the conversion stage after a failed conversion, without a second disk copy
- an explanation of why a wrong LUKS passphrase for a data disk does not fail a migration
- a clean-up that returns every object the page created, on the cluster and in vCenter, to its earlier state

![Top to bottom, with the cold and warm paths side by side: a VMware environment with vCenter and the two source VMs opt-cold and opt-warm; the namespace openshift-mtv with the plan opt-cold, the provider opt-vcenter and the warm plans; and the namespace mtv-opt-demo with the VDDK image, the convertor pods on a labelled node, the PVCs on lvms-vg1 and the migrated VMs. The cold plan carries the LUKS, excluded-disk and nested-virtualization options; the warm plans add deep inspection and a convertor node selector.](images/mtv-vsphere-options.drawio.svg)

[Download the diagram](images/mtv-vsphere-options.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels were already there.

1. The two source VMs `opt-cold` and `opt-warm` in vCenter (step 1).
2. The provider `opt-vcenter`, the maps `opt-net` and `opt-storage-rwo`, and the VDDK image in `mtv-opt-demo` (step 2).
3. The cold plan `opt-cold` with the LUKS secret, the excluded disk and nested virtualization turned off (step 5).
4. The warm plans and the deep inspection `opt-warm-inspection`, and the convertor pods that run on the labelled node (steps 4, 6 and 7).
5. The PVCs on `lvms-vg1` and the migrated VMs in `mtv-opt-demo` (steps 5 to 7).

## Terms used in this page

- **Migration Toolkit for Virtualization (MTV)**: the operator, based on the Forklift project, that copies VMs from another platform into OpenShift Virtualization.
- **Provider**: the resource that holds the address and credentials of a source (here vCenter) or a target.
- **Plan**: the resource that names the VMs to move, the maps to use and the migration type in `spec.type`.
- **Convertor pod**: the temporary pod that runs virt-v2v to make a copied guest bootable on KubeVirt. MTV also calls it the importer pod.
- **LUKS**: Linux Unified Key Setup, the disk encryption format of Linux. A LUKS disk needs a passphrase before its contents can be read.
- **Deep inspection**: a check that mounts the VM's disks through VDDK in a temporary pod and reports the guest OS, file systems and root device before any migration.
- **VDDK**: the Virtual Disk Development Kit, the VMware library that MTV uses to read disks. Warm migration and deep inspection need it.
- **Access mode**: the Kubernetes setting on a persistent volume claim that says how many nodes can mount the volume: `ReadWriteOnce`, `ReadWriteMany` or `ReadOnlyMany`.
- **ResourceQuota**: a Kubernetes object that caps the total resources the pods of one namespace can request. This page uses one to make a conversion pod fail.
- **btrfs**: the default root file system of the Fedora cloud image. libguestfs, the library behind deep inspection, cannot mount it in the MTV inspection pod.
- **Cold migration**: the source VM is powered off and its disks are copied once.
- **Warm migration**: the source VM keeps running while MTV copies changed blocks in repeated passes.

## Before you begin

You need:

- `oc` logged in to your single-node OpenShift 5.0 cluster as a cluster administrator, with MTV 5.0 installed in `openshift-mtv`, and the OpenShift web console open in a browser.
- `virtctl` 1.9 or later, `govc`, `jq`, `envsubst`, `openssl`, `ssh-keygen` and `tar` on a macOS workstation. The VM script builds the cloud-init image with `hdiutil`.
- Network access from your workstation to the vCenter of the VMware environment, and a vCenter account that can create VMs and disks in one folder.
- A route from the cluster's VPC to that VMware environment, as in the [MTV vSphere tutorial](../mtv-vsphere/README.md).
- The VDDK 9.0.0 tarball `VMware-vix-disklib-9.0.0.x86_64.tar.gz` from the Broadcom developer portal. Broadcom requires a login, so the page cannot download it for you.
- The storage class `lvms-vg1` on the cluster, a block class that supports `ReadWriteOnce`.
- Outbound internet access from the source VMs, which install VMware Tools and `cryptsetup` at first boot, and from the cluster, which pulls the build base image.
- About 30 GiB free in `lvms-vg1` and 30 GiB in the vCenter datastore. The tutorial creates no IBM Cloud resources.

The MTV installation in `openshift-mtv` owns a build config and an image stream named `vddk`. This page never creates, changes or deletes them.

Set the connection values once. Replace each value in angle brackets with the one for your environment. The password stays in your shell and is never written to a file.

```sh
export GOVC_URL=<vcenter host name>
export GOVC_USERNAME=<vcenter user>
export GOVC_PASSWORD=<vcenter password>
export GOVC_INSECURE=1
export VCENTER_HOST=$GOVC_URL
export VDDK_TARBALL=~/Downloads/VMware-vix-disklib-9.0.0.x86_64.tar.gz
export LUKS_PASSPHRASE=opt-demo-passphrase
export WORK="$(mktemp -d)"
unset GOVC_RESOURCE_POOL GOVC_DATACENTER GOVC_FOLDER GOVC_NETWORK GOVC_CLUSTER
```

`LUKS_PASSPHRASE` is a throwaway value for a disk that holds one marker file. `WORK` is a temporary folder for the SSH key and the cloud-init images. The VDDK files go in a subfolder of it, so the image build uploads nothing else. The clean-up removes it. The `unset` line clears `GOVC_` defaults left by other sessions, which send clones to the wrong resource pool.

The commands and manifests use the datacenter `IBMCloud`, the template `/IBMCloud/vm/perf-test/fedora-cloud-template`, the datastore `workload_share_v0gzt` and the network `perf-test-segment`. Replace each with yours.

Run the commands from `tutorials/mtv-vsphere-options`. Download the files for this tutorial from this page: [openshift-v5-mtv-vsphere-options.tar.gz](../../openshift-v5-mtv-vsphere-options.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Create the two source VMs in vCenter

Create a folder and clone the Fedora cloud template twice: `opt-cold` for the cold migration and `opt-warm` for the warm one. `scripts/create-vm.sh` gives each clone two extra 1 GiB disks and turns on change tracking, which deep inspection and warm migration need. The disk at `scsi0:1` holds a plain ext4 file system. The cloud-init script encrypts the disk at `scsi0:2` with LUKS at first boot, using `LUKS_PASSPHRASE`, and writes one marker file on it. Each guest installs VMware Tools. Warm migration reports a `Critical` condition on a guest without running VMware Tools.

```sh
ssh-keygen -t ed25519 -N '' -f $WORK/mtv-opt -q
export SSH_PUB_KEY="$(cat $WORK/mtv-opt.pub)"
govc folder.create /IBMCloud/vm/mtv-opt-tutorial
for k in opt-cold opt-warm; do scripts/create-vm.sh $k; done
govc vm.power -on /IBMCloud/vm/mtv-opt-tutorial/opt-cold /IBMCloud/vm/mtv-opt-tutorial/opt-warm
for k in opt-cold opt-warm; do
  until [ "$(govc object.collect -s /IBMCloud/vm/mtv-opt-tutorial/$k guest.toolsRunningStatus)" = guestToolsRunning ]; do sleep 10; done
done
govc vm.power -s /IBMCloud/vm/mtv-opt-tutorial/opt-cold
govc object.collect -s /IBMCloud/vm/mtv-opt-tutorial/opt-cold -runtime.powerState poweredOff
govc device.remove -vm /IBMCloud/vm/mtv-opt-tutorial/opt-cold cdrom-3000
govc device.ls -vm /IBMCloud/vm/mtv-opt-tutorial/opt-cold | grep -E "disk-"
govc vm.info "/IBMCloud/vm/mtv-opt-tutorial/*" | grep -E "Name|Power state"
```

```text
disk-1000-0   VirtualDisk                5,242,880 KB
disk-1000-1   VirtualDisk                1,048,576 KB
disk-1000-2   VirtualDisk                1,048,576 KB
Name:           opt-warm
  Power state:  poweredOn
Name:           opt-cold
  Power state:  poweredOff
```

Look at the output. `opt-cold` has three disks, the root disk and the two 1 GiB disks, and is `poweredOff`. `opt-warm` is `poweredOn` with its cloud-init disk still attached. A cold migration reads a powered-off VM and MTV expects no CD drive on it, so the `govc device.remove` command removed the drive after VMware Tools reported running. VMware Tools starts after the cloud-init commands, so the marker files exist by then. Quote the `*` in a path: zsh stops with "no matches found" on an unquoted glob.

## Step 2: Create the provider and the maps

Build the VDDK image in the namespace `mtv-opt-demo`, so the pods that MTV starts there pull it without extra permissions. The build uploads the whole folder you point it at, so put only the VDDK files and the Dockerfile in a folder of their own. The SSH key and the ISO images in `$WORK` must not go into the image.

Then create the vCenter provider and the maps. The provider's secret holds the credentials, the vCenter certificate, the vCenter address in the `url` key and the certificate's SHA-1 fingerprint in the `fingerprint` key. Deep inspection in step 4 reads `url` and `fingerprint`. One network map sends the VM network to the pod network. One storage map sends the datastore to `lvms-vg1` with `accessMode: ReadWriteOnce`. The access mode is new in MTV 5.0. The console sets it on the Storage maps page under Advanced options, and the `StorageMap` resource holds it as `destination.accessMode`.

```sh
oc apply -f manifests/00-namespace.yaml
mkdir $WORK/vddk-build
tar -xzf $VDDK_TARBALL -C $WORK/vddk-build
chmod -R a+rX $WORK/vddk-build/vmware-vix-disklib-distrib
printf '%s\n' 'FROM registry.access.redhat.com/ubi9/ubi-minimal:latest' 'COPY vmware-vix-disklib-distrib /vmware-vix-disklib-distrib' 'RUN mkdir -p /opt' 'ENTRYPOINT ["cp", "-r", "/vmware-vix-disklib-distrib", "/opt"]' > $WORK/vddk-build/Dockerfile
oc new-build --name vddk-build --binary --strategy=docker --to=vddk-build:9.0.0 -n mtv-opt-demo
oc start-build vddk-build --from-dir=$WORK/vddk-build --follow -n mtv-opt-demo
govc about.cert -show > $WORK/vcenter.pem
export VCENTER_FINGERPRINT=$(govc about.cert -k -json | jq -r .thumbprintSHA1)
oc create secret generic opt-vcenter -n openshift-mtv --from-literal=url="https://$VCENTER_HOST/sdk" --from-literal=user="$GOVC_USERNAME" --from-literal=password="$GOVC_PASSWORD" --from-literal=fingerprint="$VCENTER_FINGERPRINT" --from-file=cacert=$WORK/vcenter.pem
envsubst < manifests/01-provider.yaml | oc apply -f -
oc apply -f manifests/02-maps.yaml
oc wait provider/opt-vcenter -n openshift-mtv --for=condition=Ready --timeout=5m
oc get provider,networkmap,storagemap -n openshift-mtv
```

```text
Push successful
secret/opt-vcenter created
provider.forklift.konveyor.io/opt-vcenter created
networkmap.forklift.konveyor.io/opt-net created
storagemap.forklift.konveyor.io/opt-storage-rwo created
provider.forklift.konveyor.io/opt-vcenter condition met
NAME                                        TYPE        STATUS   READY   CONNECTED   INVENTORY   URL
provider.forklift.konveyor.io/host          openshift   Ready    True    True        True
provider.forklift.konveyor.io/opt-vcenter   vsphere     Ready    True    True        True        https://vcenter.example.com/sdk

NAME                                      READY   AGE
networkmap.forklift.konveyor.io/opt-net   True    3s

NAME                                              READY   AGE
storagemap.forklift.konveyor.io/opt-storage-rwo   True    3s
```

<!-- ev: govc-thumbprint-sha256 -->
With govc 0.56, `govc about.cert -thumbprint` prints the host name and a SHA-256 hash instead of the SHA-1 fingerprint. The provider still goes `Ready` with that value, but the deep-inspection pod in step 4 fails within seconds and its logs are empty. The `-json` form returns the SHA-1 value.

Look at the output. The build ends with `Push successful`. The provider `opt-vcenter` is `Ready`, `Connected` and has an inventory. The network map and the storage map are `Ready`. The `chmod` is needed because the files in the Broadcom archive have mode 0640 and the init container runs as a non-root user.

## Step 3: Filter the VMs by guest OS in the console

The plan wizard in MTV 5.0 shows the guest OS of each VM and has a Guest OS filter. The filter is a free-text box. It is not a list of supported guest OSes. Open the wizard and check how the filter treats the two lab VMs. The wizard creates no plan until you finish it, so cancel it at the end.

1. In the OpenShift web console, open **Migration for Virtualization** and then **Migration plans**, and click **Create plan**.
2. On the **General** page, enter the plan name `opt-console`, the project `openshift-mtv`, the source provider `opt-vcenter` and the target provider `host`. Select a **Target project**, for example `mtv-opt-demo`, because the wizard does not continue without one. Click **Next**.
3. On the **Virtual machines** page, search for `opt-`. If the **Guest OS** column is missing, click **Manage columns** and select it.
4. Open the guest OS filter in the toolbar of the VM list and enter `Fedora`.
5. Read the list of VMs that remains. The wizard continues with the **Network map**, **Storage map** and **Migration type** pages, which this tutorial sets in manifests.
6. Click **Cancel**.

![The Virtual machines page of the plan wizard with the Guest OS filter set to Fedora. The VMs opt-cold and opt-warm are listed with the guest OS Red Hat Fedora (64-bit).](images/step3-vm-guest-os-filter.png)

<!-- ev: guest-os-filter -->
Both lab VMs show the guest OS `Red Hat Fedora (64-bit)` and stay in the list with the filter `Fedora`.

## Step 4: Start deep inspection on the warm VM

Deep inspection starts a temporary pod in `mtv-opt-demo` that uses VDDK to open the disks of `opt-warm` and reports its guest OS, file systems and root device. MTV takes a snapshot of the VM for the check, which does not change the VM's power state. The inspection is a `Conversion` resource with `spec.type: DeepInspection`. The console starts the same resource with **Inspect VMs** on a plan or provider page.

<!-- ev: deep-inspection-secrets -->
Deep inspection reads its secrets differently from a plan:

- The provider secret needs the keys `url`, `user`, `password` and `fingerprint`. A key named `thumbprint` is ignored.
- The pod mounts its secrets from its own namespace, `mtv-opt-demo`, so copy `opt-vcenter` and `opt-luks` there.
- The pod reads LUKS keys from files, and each key name must be a number. The key here is named `0`. The plan in step 5 accepts any key name, so it reads the same secret.

```sh
for ns in openshift-mtv mtv-opt-demo; do
  oc create secret generic opt-luks -n $ns --from-literal=0="$LUKS_PASSPHRASE"
done
oc create secret generic opt-vcenter -n mtv-opt-demo --from-literal=url="https://$VCENTER_HOST/sdk" --from-literal=user="$GOVC_USERNAME" --from-literal=password="$GOVC_PASSWORD" --from-literal=fingerprint="$VCENTER_FINGERPRINT"
export VM_MOREF=$(govc ls -i /IBMCloud/vm/mtv-opt-tutorial/opt-warm | cut -d: -f2)
envsubst < manifests/03-inspection.yaml | oc apply -f -
oc wait conversion/opt-warm-inspection -n openshift-mtv --for=jsonpath='{.status.phase}'=Failed --timeout=15m
oc get conversion opt-warm-inspection -n openshift-mtv -o yaml
```

```text
secret/opt-luks created
secret/opt-luks created
secret/opt-vcenter created
conversion.forklift.konveyor.io/opt-warm-inspection created
conversion.forklift.konveyor.io/opt-warm-inspection condition met
```

With the SHA-1 fingerprint, the inspection pod logs `Using vCenter thumbprint` and runs. The inspection takes about 2.5 minutes and ends with `phase: Failed`. The `status` block of the run:

```yaml
status:
  conditions:
  - category: Critical
    message: 'The conversion has failed: conversion pod failed'
    status: "True"
    type: ConversionFailed
  message: 'The conversion has failed: conversion pod failed'
  phase: Failed
  pod:
    name: opt-warm-inspection-deep-inspection-92cml
    namespace: mtv-opt-demo
  snapshot: {}
  stage: Finished
```

`status.inspectionResult` is empty. The inspection pod connected with VDDK and read all three disks. It found `/dev/sda4` with `TYPE=btrfs` and `/dev/sdc` with `TYPE=crypto_LUKS`. Then it logged:

```text
guestfsd: error: mount exited with status 32: mount: /tmp/btrfsXXXX: unknown filesystem type 'btrfs'.
virt-inspector: no operating system could be detected inside this disk image.
```

<!-- ev: deep-inspection-btrfs -->
Deep inspection cannot read the Fedora cloud image, because its root file system is btrfs and the libguestfs appliance in the inspection pod cannot mount it. The pod log then ends with the line `virt-inspector failed - disk appears to be encrypted`. That line is misleading here, because the LUKS key was found. Deep inspection needs a guest whose file systems libguestfs can read, such as ext4 or xfs. The lab vCenter has no cloud-init Linux template with an ext4 or xfs root to clone instead, so this tutorial shows the failure and goes on.

<!-- ev: conversion-pod-left -->
Deleting a failed `Conversion` does not remove its pod. It may or may not leave the snapshot `forklift-deep-inspection` on the VM: one run left it and another run found none. Remove the pod and the snapshot if it exists:

```sh
oc delete conversion opt-warm-inspection -n openshift-mtv
oc delete $(oc get pods -n mtv-opt-demo -o name | grep opt-warm-inspection) -n mtv-opt-demo
govc snapshot.remove -vm /IBMCloud/vm/mtv-opt-tutorial/opt-warm forklift-deep-inspection
```

```text
conversion.forklift.konveyor.io "opt-warm-inspection" deleted from openshift-mtv namespace
pod "opt-warm-inspection-deep-inspection-92cml" deleted from mtv-opt-demo namespace
govc: no snapshots for this VM
```

When MTV already removed the snapshot, `govc` reports `no snapshots for this VM` and changes nothing, so the command is safe to run either way.

## Step 5: Migrate the cold VM with a stored LUKS secret and three more options

Create a cold plan for `opt-cold` that uses these options in one place:

- `luks` names the secret `opt-luks` for the encrypted disk.
- `excludeDisks: [scsi0:1]` leaves the plain disk out. The address is the vSphere bus address, controller and unit.
- `enableNestedVirtualization: false` adds the CPU features `vmx` and `svm` to the target VM with the policy `disable`, so the VM cannot use nested virtualization whatever the source setting.
- The plan uses the storage map `opt-storage-rwo`, whose `accessMode: ReadWriteOnce` is set in the map, so the volumes MTV creates ask for `ReadWriteOnce` on `lvms-vg1`.

Create the plan, start the migration and wait for it to finish.
<!-- ev: timings -->
The migration took about 3 minutes. Then read the volume claims, the VM's CPU features and the contents of the migrated guest. The plan shows the warnings `NetMapPreservingIPsOnPodNetwork` and `VMMissingGuestIPs`. Both are expected here, because the network map sends the VM to the pod network and the VM has no IP address in vCenter while it is powered off. Neither blocks the plan.

```sh
oc apply -f manifests/04-plan-cold.yaml
oc wait plan/opt-cold -n openshift-mtv --for=condition=Ready --timeout=15m
oc apply -f manifests/05-migration-cold.yaml
oc wait migration/opt-cold -n openshift-mtv --for=condition=Succeeded --timeout=60m
oc get pvc -n mtv-opt-demo -o custom-columns=NAME:.metadata.name,MODES:.spec.accessModes,SIZE:.spec.resources.requests.storage,CLASS:.spec.storageClassName
oc get vm opt-cold -n mtv-opt-demo -o jsonpath='{.spec.template.spec.domain.cpu.features}{"\n"}'
oc wait vmi/opt-cold -n mtv-opt-demo --for=condition=Ready --timeout=10m
scripts/check-guest.sh opt-cold
```

The output of the run:

```text
NAME                             MODES             SIZE         CLASS
opt-cold-opt-cold-disk-0-xxcc2   [ReadWriteOnce]   5368709120   lvms-vg1
opt-cold-opt-cold-disk-1-947wv   [ReadWriteOnce]   1073741824   lvms-vg1
[{"name":"vmx","policy":"disable"},{"name":"svm","policy":"disable"}]
virtualmachineinstance.kubevirt.io/opt-cold condition met
zram0  1.8G swap
vda      5G 
vdb      1G crypto_LUKS
luks-device: /dev/vdb
luks-disk-marker
```


<!-- ev: excluded-disk-skipped -->
<!-- ev: rwo-access-mode -->
<!-- ev: no-nesting-features -->
<!-- ev: luks-secret-opens -->
Two volume claims exist, for the root disk and the LUKS disk, and the plain disk has none. The `MODES` column shows `ReadWriteOnce` and the `CLASS` column shows `lvms-vg1`. The CPU features list `vmx` and `svm` with the policy `disable`. Inside the guest, `lsblk` lists the root disk `vda`, the LUKS disk `vdb` and the swap device `zram0`. The guest script opens the LUKS disk with the passphrase and prints `luks-disk-marker`, which shows that the encrypted disk arrived intact.

### Known issue: a `ReadWriteMany` map on the file storage class

<!-- ev: rwx-importer-oom -->
A storage map that sent the datastore to the file storage class `ibmc-vpc-file-vm` with `accessMode: ReadWriteMany` was run in the same lab. The access mode reached the volume claims, which showed `ReadWriteMany`. The disk transfer never finished. The CDI importer pods, which have a memory limit of 600M, were killed for running out of memory (`OOMKilled`) at about 10% of the 5 GiB disk and restarted about 26 times in 12 minutes. The file class also rounded the 5 GiB and 1 GiB volumes up to `10Gi`. This page uses `ReadWriteOnce` on `lvms-vg1` for that reason.

## Step 6: Run a warm migration with a convertor node selector and a forced failure

Create a warm plan for `opt-warm` that sets `convertorNodeSelector` to `opt-convertor: "true"`. MTV 5.0 applies a node selector to the convertor pods of a warm migration. Earlier releases applied it to cold migrations only. Label the node first, because a selector that matches no node leaves the pod `Pending`.

The next step resumes a migration after a failed conversion, so this step needs a failure. <!-- ev: wrong-luks-no-fail -->
A wrong LUKS passphrase does not cause one. virt-v2v opens only the LUKS devices that hold the operating system. The LUKS disk in this tutorial is a data disk, so virt-v2v never opens it and the migration succeeds with any passphrase. The trigger that was run is a ResourceQuota that limits memory in `mtv-opt-demo` to 6Gi. The convertor pod asks for an 8Gi memory limit, so Kubernetes refuses to create it and the conversion fails after the disks are copied. The CDI importer pods stay under the quota.

The plan turns preflight inspection off with `runPreflightInspection: false`, because preflight inspection cannot read the btrfs root file system, as step 4 showed.

Start the migration. When the first copy pass runs, set a cutover time a minute from now. MTV then powers the source off, copies the last changed blocks and runs the conversion, which fails on the quota. The migration took about 2 to 4 minutes.

```sh
oc apply -f manifests/06-quota.yaml
NODE=$(oc get nodes -o jsonpath='{.items[0].metadata.name}')
oc label node $NODE opt-convertor=true
oc apply -f manifests/07-plan-warm.yaml
oc wait plan/opt-warm -n openshift-mtv --for=condition=Ready --timeout=15m
oc apply -f manifests/08-migration-warm.yaml
oc wait migration/opt-warm -n openshift-mtv --for=jsonpath='{.status.vms[0].pipeline[?(@.name=="DiskTransfer")].phase}'=Running --timeout=30m
CUTOVER=$(date -u -v+1M +%Y-%m-%dT%H:%M:%SZ)
oc patch migration/opt-warm -n openshift-mtv --type merge -p "{\"spec\":{\"cutover\":\"$CUTOVER\"}}"
oc wait migration/opt-warm -n openshift-mtv --for=condition=Failed --timeout=60m
oc get migration opt-warm -n openshift-mtv -o jsonpath='{range .status.vms[0].pipeline[*]}{.name}{"\t"}{.phase}{"\n"}{end}'
oc get migration opt-warm -n openshift-mtv -o jsonpath='{.status.vms[0].error.reasons}{"\n"}'
```

The pipeline of the run:

```text
Initialize	Completed
DiskTransfer	Completed
Cutover	Completed
ImageConversion	Running
VirtualMachineCreation	Pending
WaitForFinalSnapshotConsolidation	Pending
["The conversion has failed: pods \"opt-warm-vm-4667-clvvl\" is forbidden: exceeded quota: opt-block, requested: limits.memory=8Gi, used: limits.memory=60M, limited: limits.memory=6Gi"]
```


<!-- ev: node-selector-importer -->
During the disk transfer, the CDI importer pods carried the node selector `opt-convertor:true`, so the selector reaches them in a warm migration. To check it, run `oc get pods -n mtv-opt-demo -o custom-columns=NAME:.metadata.name,SELECTOR:.spec.nodeSelector` while the transfer runs. The source VM `opt-warm` stays powered off after the failure. Do not power it on: the resume in the next step needs the copied disks to match the source.

## Step 7: Resume the warm migration as a new migration

Delete the quota, then create a second `Migration` for the same plan with `resumeConversion: true`. MTV 5.0 starts it at the conversion stage and does not copy the disks again. Red Hat lists this as a Technology Preview feature. It needs a failed plan, a finished disk copy and a source VM that has not been powered on since the failure. The plan shows the condition `ConversionResumable` while these hold.

<!-- ev: resume-new-migration -->
Setting `resumeConversion` on the failed `opt-warm` migration does nothing, because the controller logs `Migration ignored`. The resume must be a new `Migration`.

```sh
oc delete resourcequota opt-block -n mtv-opt-demo
oc apply -f manifests/09-migration-warm-resume.yaml
oc wait migration/opt-warm-resume -n openshift-mtv --for=condition=Succeeded --timeout=60m
oc get migration opt-warm-resume -n openshift-mtv -o jsonpath='{range .status.vms[0].pipeline[*]}{.name}{"\t"}{.phase}{"\t"}{.started}{"\n"}{end}'
oc wait vmi/opt-warm -n mtv-opt-demo --for=condition=Ready --timeout=10m
scripts/check-guest.sh opt-warm
```

The output of the run:

```text
Initialize	Completed	2026-11-13T19:06:33Z
ImageConversion	Completed	2026-11-13T19:06:37Z
VirtualMachineCreation	Completed	2026-11-13T19:08:39Z
virtualmachineinstance.kubevirt.io/opt-warm condition met
zram0  1.8G swap
vda      5G 
vdb      1G ext4
vdc      1G crypto_LUKS
luks-device: /dev/vdc
luks-disk-marker
```


The migration reports `Succeeded`. The resume ran only `Initialize`, `ImageConversion` and `VirtualMachineCreation`. It has no `DiskTransfer` phase, which shows that MTV did not copy the disks again. The guest script prints `luks-disk-marker`. The guest can take a short time to accept SSH after the VM is ready, so the script retries. The console offers the same action: on the plan with the status `Incomplete`, click **Resume**.

## Clean-up

Run this clean-up in the shell where you ran step 6, because `NODE` is set there. In a new shell, set `NODE` first with the `oc get nodes` command from step 6, or `oc label node` stops with the error "no name was specified".

Delete the migrations, plans, maps, provider and secrets in `openshift-mtv`, the conversion records MTV leaves there, the quota, the node label, the target namespace (which holds the VDDK image build) and the vCenter folder with both VMs and their disk images. Then check that nothing is left. The commands name only objects this page created. The `vddk` build config and image stream that MTV owns stay as they are.

```sh
oc delete -f manifests/05-migration-cold.yaml -f manifests/08-migration-warm.yaml -f manifests/09-migration-warm-resume.yaml --ignore-not-found
oc delete -f manifests/04-plan-cold.yaml -f manifests/07-plan-warm.yaml --ignore-not-found
oc delete -f manifests/02-maps.yaml --ignore-not-found
oc delete provider/opt-vcenter secret/opt-vcenter secret/opt-luks -n openshift-mtv --ignore-not-found
for o in $(oc get conversion,pod,secret -n openshift-mtv -o name | grep -E '/opt-'); do oc delete $o -n openshift-mtv; done
oc delete resourcequota opt-block -n mtv-opt-demo --ignore-not-found
oc label node $NODE opt-convertor-
oc delete namespace mtv-opt-demo --wait=true
govc vm.destroy /IBMCloud/vm/mtv-opt-tutorial/opt-cold /IBMCloud/vm/mtv-opt-tutorial/opt-warm
govc datastore.rm -ds workload_share_v0gzt mtv-opt-tutorial
govc object.destroy /IBMCloud/vm/mtv-opt-tutorial
rm -r "$WORK"
oc get plan,provider,networkmap,storagemap,migration,conversion -n openshift-mtv
oc get bc/vddk imagestream/vddk -n openshift-mtv
oc get nodes -l opt-convertor --no-headers 2>/dev/null | wc -l
oc get pv | grep -c mtv-opt-demo
govc find /IBMCloud/vm -name 'opt-*' | wc -l
unset WORK VDDK_TARBALL GOVC_USERNAME GOVC_PASSWORD LUKS_PASSPHRASE SSH_PUB_KEY VCENTER_HOST VCENTER_FINGERPRINT VM_MOREF NODE
```

```text
NAME                                        TYPE        STATUS   READY   CONNECTED   INVENTORY
provider.forklift.konveyor.io/host          openshift   Ready    True    True        True
NAME                                  TYPE     FROM         LATEST
buildconfig.build.openshift.io/vddk   Docker   Dockerfile   4

NAME                                  IMAGE REPOSITORY                                                      TAGS   UPDATED
imagestream.image.openshift.io/vddk   image-registry.openshift-image-registry.svc:5000/openshift-mtv/vddk
0
0
0
```

The listing shows no object from this page. Only the provider `host` remains in `openshift-mtv`, the build config `vddk` and image stream `vddk` that MTV owns are still listed, and the three counts are `0`. The `oc get plan` line also lists the Hyper-V conversion records from earlier tutorials if they still exist.

## Next steps

- The MTV 5.0 options for Windows source VMs (VMware driver removal, post-migration status, vNIC IP mode) need a Windows VM on the vSphere lab and two ForkliftController settings, and are not in this page.
- Run a [cold and warm migration with the VDDK upload and without VDDK](../mtv-vsphere-vddk/README.md) to see what VDDK changes.
- Read the Red Hat documentation for the options in this page: [MTV 5.0 planning guide](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index) and [MTV 5.0 migrating guide](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/migrating_your_virtual_machines_to_red_hat_openshift_virtualization/index).

## Where these come from

- [MTV 5.0 migrating guide (Red Hat)](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/migrating_your_virtual_machines_to_red_hat_openshift_virtualization/index)
- [MTV 5.0 planning guide (Red Hat)](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index)
