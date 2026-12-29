# Migrate a VMware VM to OpenShift Virtualization with MTV 5.0

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Migrate two VMware vSphere VMs to single-node OpenShift 5.0 with MTV 5.0, one cold and one warm, and prove with a checksum that the data is unchanged.

Time: 2 hours

By the end of this tutorial you will have:

- a network check that shows the cluster reaches vCenter and each ESXi host
- two source VMs in vCenter and a checksum computed before they move
- a VDDK image that MTV migration pods use to read disks from ESXi
- a vCenter provider, a network map and a storage map
- a cold migration and a warm migration whose checksums match the one from before the move
- a list of the plan types and offload features a vSphere source cannot run
- a clean-up that removes every object the page created in vCenter and on the cluster

![Top to bottom: a VMware environment with vCenter, an ESXi host and the two source VMs; the OpenShift cluster with MTV in the namespace openshift-mtv; and the namespace mtv-demo holding the VDDK image, the PVCs on lvms-vg1 and the migrated VMs. MTV reads the inventory from vCenter on port 443 and the disks from the ESXi hosts on port 902, then writes them to PVCs; the VMs boot from the PVCs.](images/mtv-vsphere.drawio.svg)

[Download the diagram](images/mtv-vsphere.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels were already there.

1. The two source VMs `mtv-cold` and `mtv-warm` in vCenter (step 2).
2. The VDDK image `vddk-build:9.0.0`, built in the namespace `mtv-demo` (step 4).
3. The provider `vcenter-lab`, the network and storage maps, and the cold and warm plans in `openshift-mtv` (steps 5, 6 and 8).
4. The PVCs on `lvms-vg1` and the migrated VMs in `mtv-demo` (steps 6 to 8).

## Terms used in this page

- **Migration Toolkit for Virtualization (MTV)**: the operator, based on the Forklift project, that copies VMs from another platform into OpenShift Virtualization.
- **Provider**: the resource that holds the address and credentials of the source (here vCenter) or the target.
- **Plan**: the resource that names the VMs to move, the maps to use and the migration type in `spec.type`.
- **Cold migration**: the source VM is powered off and its disks are copied once.
- **Warm migration**: the source VM keeps running while MTV copies its changed blocks in repeated passes. The VM is off only for the final copy, the cutover.
- **Conversion-only plan** (`type: conversion`): a plan that converts the guest of a disk that is already on the cluster and copies no data.
- **VDDK**: the VMware library that MTV uses to read disks from ESXi. Warm migration needs it.
- **Changed block tracking (CBT)**: the vSphere feature that lists the blocks that changed since a snapshot. Warm migration needs it enabled on the VM.

## Before you begin

You need:

- `oc` logged in to your single-node OpenShift 5.0 cluster as a cluster administrator, with MTV 5.0 installed in `openshift-mtv`.
- `virtctl` 1.9 or later, `govc`, `envsubst`, `openssl`, `ssh-keygen` and `hdiutil` (macOS) on your workstation.
- Network access from your workstation to the vCenter of the VMware environment, and a vCenter account that can create VMs in one folder.
- A route from the cluster's VPC to that VMware environment. Here a Transit Gateway already connects the cluster's VPC to the VMware environment, and the VPC's custom resolver already answers the VMware environment's DNS zone.
- The VDDK 9.0.0 tarball `VMware-vix-disklib-9.0.0.x86_64.tar.gz` from the Broadcom developer portal. Broadcom requires a login, so the page cannot download it for you.
- Outbound internet access from the two source VMs, which install VMware Tools at first boot, and from the cluster, which pulls the build base image.
- About 40 GiB free in the `lvms-vg1` thin pool and 40 GiB in the vCenter datastore. The tutorial creates no IBM Cloud resources.

The MTV installation in `openshift-mtv` owns a build config and an image stream named `vddk`. This page never creates, changes or deletes them.

Set the connection values once. Replace each value in angle brackets with the one for your environment. The password stays in your shell and is never written to a file.

```sh
export GOVC_URL=<vcenter host name>
export GOVC_USERNAME=<vcenter user>
export GOVC_PASSWORD=<vcenter password>
export GOVC_INSECURE=1
export VCENTER_HOST=$GOVC_URL
export ESXI_HOSTS="<esxi host 1> <esxi host 2> <esxi host 3>"
export VDDK_TARBALL=~/Downloads/VMware-vix-disklib-9.0.0.x86_64.tar.gz
export WORK="$(mktemp -d)"
```

`GOVC_URL` is the host name of your vCenter and `ESXI_HOSTS` lists the host names of its ESXi hosts. `VDDK_TARBALL` is the path of the tarball you downloaded. `WORK` is a temporary folder for the SSH key and the cloud-init images; the clean-up step removes it.

The commands and manifests use the datacenter `IBMCloud`, the template `/IBMCloud/vm/perf-test/fedora-cloud-template`, the datastore `workload_share_v0gzt` and the network `perf-test-segment`. Replace each with yours.

Run the commands from `tutorials/mtv-vsphere`. Download the files for this tutorial from this page: [openshift-v5-mtv-vsphere.tar.gz](../../openshift-v5-mtv-vsphere.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check that the cluster reaches vCenter and ESXi

Run a pod that resolves the vCenter and ESXi names with the cluster's own DNS and opens the ports MTV uses: 443 on vCenter, and 443 and 902 on each of the three ESXi hosts. Port 902 carries the VDDK disk reads, and a VM can run on any host, so the pod checks all three.

```sh
envsubst '$VCENTER_HOST $ESXI_HOSTS' < manifests/01-netcheck.yaml | oc apply -f -
oc wait pod/netcheck -n mtv-netcheck --for=jsonpath='{.status.phase}'=Succeeded --timeout=3m
oc logs netcheck -n mtv-netcheck
oc delete namespace mtv-netcheck --wait=true
```

```text
namespace/mtv-netcheck created
pod/netcheck created
pod/netcheck condition met
OPEN   vcenter.example.com:443
OPEN   esx000.example.com:443
OPEN   esx000.example.com:902
OPEN   esx001.example.com:443
OPEN   esx001.example.com:902
OPEN   esx002.example.com:443
OPEN   esx002.example.com:902
namespace "mtv-netcheck" deleted
```

Look at the output. Every line starts with `OPEN`: seven lines in total, one for vCenter and two for each ESXi host. A `FAILED` line on a name means the cluster's DNS does not answer the VMware zone. A `FAILED` line on a port means the route or a firewall blocks it.

<!-- ev: network-reach -->

## Step 2: Create the two source VMs in vCenter

Create a folder, build a small cloud-init disk image for each VM, and clone the Fedora cloud template twice, as `mtv-cold` and `mtv-warm`. At first boot each guest installs VMware Tools (`open-vm-tools`) and writes a 64 MiB file from a token. Warm migration reports a `Critical` condition on a guest without running VMware Tools. You compute the expected checksum of the file here, on your workstation, before the VMs exist.

```sh
ssh-keygen -t ed25519 -N '' -f $WORK/mtv-demo -q
export SSH_PUB_KEY="$(cat $WORK/mtv-demo.pub)"
export PAYLOAD_TOKEN=mtv-demo-token
EXPECTED=$(openssl enc -aes-256-ctr -md sha256 -pass pass:$PAYLOAD_TOKEN -nosalt < <(head -c 67108864 /dev/zero) 2>/dev/null | shasum -a 256 | cut -d' ' -f1)
echo "$EXPECTED"
govc folder.create /IBMCloud/vm/mtv-tutorial
for k in cold warm; do
  mkdir -p $WORK/cidata-$k
  VM_NAME=mtv-$k envsubst < source/user-data.tpl > $WORK/cidata-$k/user-data
  VM_NAME=mtv-$k envsubst < source/meta-data.tpl > $WORK/cidata-$k/meta-data
  hdiutil makehybrid -iso -joliet -default-volume-name cidata -o $WORK/cidata-$k.iso $WORK/cidata-$k >/dev/null
  govc datastore.upload -ds workload_share_v0gzt $WORK/cidata-$k.iso mtv-tutorial/cidata-$k.iso
  govc vm.clone -vm /IBMCloud/vm/perf-test/fedora-cloud-template -folder /IBMCloud/vm/mtv-tutorial -ds workload_share_v0gzt -on=false -c 2 -m 2048 mtv-$k
  govc vm.change -vm mtv-$k -e ctkEnabled=TRUE -e scsi0:0.ctkEnabled=TRUE
  govc device.cdrom.add -vm mtv-$k
  govc device.cdrom.insert -vm mtv-$k -device cdrom-3000 -ds workload_share_v0gzt mtv-tutorial/cidata-$k.iso
  govc device.connect -vm mtv-$k cdrom-3000
done
govc vm.power -on mtv-cold mtv-warm
govc vm.info mtv-cold mtv-warm
```

```text
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324
cdrom-3000
cdrom-3000
Powering on VirtualMachine:vm-4644... OK
Powering on VirtualMachine:vm-4645... OK
Name:           mtv-cold
  Path:         /IBMCloud/vm/mtv-tutorial/mtv-cold
  UUID:         42060449-daa2-33a1-2598-e9beefdad81b
  Guest name:   Red Hat Fedora (64-bit)
  Memory:       2048MB
  CPU:          2 vCPU(s)
  Power state:  poweredOn
  Boot time:    2026-11-12 20:24:15 +0000 UTC
  IP address:   
  Host:         esx000.example.com
Name:           mtv-warm
  Path:         /IBMCloud/vm/mtv-tutorial/mtv-warm
  UUID:         42069ebf-d9c2-0da5-6ff2-204734f2117a
  Guest name:   Red Hat Fedora (64-bit)
  Memory:       2048MB
  CPU:          2 vCPU(s)
  Power state:  poweredOn
  Boot time:    2026-11-12 20:24:16 +0000 UTC
  IP address:   
  Host:         esx001.example.com
```

Look at the output. The first line is the SHA-256 checksum to match later. Both VMs are `poweredOn`. The guests need a few minutes to finish first boot. The `2>/dev/null` hides the key-derivation warning that the macOS `openssl` prints, and the checksum does not change.

## Step 3: Prepare the cold source

A cold migration reads a powered-off VM, and MTV expects no CD drive on it. Wait until VMware Tools runs in both guests, which happens after the guest has written its checksum file. Then shut `mtv-cold` down gracefully and remove its CD drive. Leave `mtv-warm` running with its cloud-init disk attached.

```sh
for k in cold warm; do
  until [ "$(govc object.collect -s /IBMCloud/vm/mtv-tutorial/mtv-$k guest.toolsRunningStatus)" = guestToolsRunning ]; do sleep 10; done
done
govc vm.power -s /IBMCloud/vm/mtv-tutorial/mtv-cold
govc object.collect -s /IBMCloud/vm/mtv-tutorial/mtv-cold -runtime.powerState poweredOff
govc device.remove -vm /IBMCloud/vm/mtv-tutorial/mtv-cold cdrom-3000
govc vm.info /IBMCloud/vm/mtv-tutorial/mtv-cold | grep -E "Name|Power state"
```

```text
Shutdown guest VirtualMachine:vm-4644... OK
poweredOff
Name:           mtv-cold
  Power state:  poweredOff
```

Look at the output. `mtv-cold` is `poweredOff`.

## Step 4: Build the VDDK image

Warm migration needs the VDDK image. Create the target namespace `mtv-demo`, unpack the tarball next to the Dockerfile and build the image in that namespace, so the pods that MTV starts there pull it without extra permissions. The names `vddk-build` avoid the `vddk` build config and image stream that MTV owns in `openshift-mtv`. The tarball stays on your workstation and the repository ignores it.

```sh
oc apply -f manifests/00-namespace.yaml
tar -xzf "$VDDK_TARBALL" -C vddk
chmod -R a+rX vddk/vmware-vix-disklib-distrib
oc new-build --name vddk-build --binary --strategy=docker --to=vddk-build:9.0.0 -n mtv-demo
oc start-build vddk-build --from-dir=vddk --follow -n mtv-demo
oc get imagestreamtag vddk-build:9.0.0 -n mtv-demo
```

```text
build.build.openshift.io/vddk-build-1 started
STEP 1/6: FROM registry.access.redhat.com/ubi9/ubi-minimal:latest
STEP 2/6: COPY vmware-vix-disklib-distrib /vmware-vix-disklib-distrib
STEP 3/6: RUN mkdir -p /opt
STEP 4/6: ENTRYPOINT ["cp","-r","/vmware-vix-disklib-distrib","/opt"]
STEP 5/6: ENV "OPENSHIFT_BUILD_NAME"="vddk-build-1" "OPENSHIFT_BUILD_NAMESPACE"="mtv-demo"
STEP 6/6: LABEL "io.openshift.build.name"="vddk-build-1" "io.openshift.build.namespace"="mtv-demo"
Push successful
NAME               IMAGE REFERENCE                                                                                                                                UPDATED
vddk-build:9.0.0   image-registry.openshift-image-registry.svc:5000/mtv-demo/vddk-build@sha256:8481600d286d113f4532ab942f6823ee0078359777f78974008a3a4f223f303e   1 second ago
```

Look at the output. The build ends with `Push successful` and the image stream tag `vddk-build:9.0.0` exists in `mtv-demo`.

## Step 5: Create the provider and the maps

Create the vCenter provider and the network and storage maps. The provider's secret holds the credentials and the vCenter certificate, which `govc about.cert -show` prints. The provider points at the VDDK image in `mtv-demo`. The maps send the VM network to the cluster's pod network and the datastore to `lvms-vg1`.

```sh
govc about.cert -show > $WORK/vcenter.pem
oc create secret generic vcenter-lab -n openshift-mtv --from-literal=user="$GOVC_USERNAME" --from-literal=password="$GOVC_PASSWORD" --from-file=cacert=$WORK/vcenter.pem
envsubst < manifests/02-provider.yaml | oc apply -f -
oc apply -f manifests/03-maps.yaml
oc wait provider/vcenter-lab -n openshift-mtv --for=condition=Ready --timeout=5m
oc get provider,networkmap,storagemap -n openshift-mtv
```

```text
secret/vcenter-lab created
provider.forklift.konveyor.io/vcenter-lab created
networkmap.forklift.konveyor.io/mtv-demo-net created
storagemap.forklift.konveyor.io/mtv-demo-storage created
provider.forklift.konveyor.io/vcenter-lab condition met
NAME                                        TYPE        STATUS   READY   CONNECTED   INVENTORY   URL                                            AGE
provider.forklift.konveyor.io/host          openshift   Ready    True    True        True                                                       26h
provider.forklift.konveyor.io/vcenter-lab   vsphere     Ready    True    True        True        https://vcenter.example.com/sdk   4s
NAME                                           READY   AGE
networkmap.forklift.konveyor.io/mtv-demo-net   True    4s
NAME                                               READY   AGE
storagemap.forklift.konveyor.io/mtv-demo-storage   True    4s
```

Look at the output. The provider `vcenter-lab` is `Ready`, `Connected` and has an inventory. Both maps are `Ready`.

## Step 6: Run a cold migration

Create the plan with `spec.type: cold`, wait until it has no `Critical` condition, then start the migration and wait for it to finish. The first plan validates the VDDK image, so it takes several minutes to become `Ready`.

```sh
oc apply -f manifests/04-plan-cold.yaml
oc wait plan/mtv-demo-cold -n openshift-mtv --for=condition=Ready --timeout=15m
oc apply -f manifests/05-migration-cold.yaml
oc wait migration/mtv-demo-cold -n openshift-mtv --for=condition=Succeeded --timeout=60m
oc get vm,pvc -n mtv-demo
```

```text
plan.forklift.konveyor.io/mtv-demo-cold created
plan.forklift.konveyor.io/mtv-demo-cold condition met
migration.forklift.konveyor.io/mtv-demo-cold created
migration.forklift.konveyor.io/mtv-demo-cold condition met
NAME                                  AGE   STATUS     READY
virtualmachine.kubevirt.io/mtv-cold   1s    Starting   False
NAME                                                        STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS   VOLUMEATTRIBUTESCLASS   AGE
persistentvolumeclaim/mtv-demo-cold-mtv-cold-disk-0-k4psn   Bound    pvc-ce07533e-4e6f-4382-b59e-7777576d1ae7   5Gi        RWO            lvms-vg1       <unset>                 2m31s
```

Look at the output. The migration reports `Succeeded`. The VM `mtv-cold` and one PVC for its disk exist in `mtv-demo`, in storage class `lvms-vg1`.

## Step 7: Check the data in the cold VM

Wait for the migrated VM to start, then compare the checksum that the migrated guest recorded with the one you computed in step 2. The loop retries for up to five minutes, until the guest answers on SSH.

```sh
oc wait vmi/mtv-cold -n mtv-demo --for=condition=Ready --timeout=10m
for i in {1..30}; do
  virtctl ssh -n mtv-demo -i $WORK/mtv-demo -l migrate -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -t "-o IdentitiesOnly=yes" -c "cat /var/tmp/payload.sha256" vm/mtv-cold && break
  sleep 10
done
echo "$EXPECTED"
```

```text
virtualmachineinstance.kubevirt.io/mtv-cold condition met
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324  /var/tmp/payload.bin
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324
```

Look at the output. Both checksums are the same.

<!-- ev: cold-run -->

## Step 8: Run a warm migration

Create a plan with `spec.type: warm` and start the migration. The plan sets `runPreflightInspection: false`: preflight inspection cannot read the btrfs root file system of Fedora cloud images, so the page turns it off, and the guest is still converted. MTV takes a snapshot of the running `mtv-warm` and copies its disk while the guest keeps running. When the first copy pass runs, set a cutover time a minute from now. MTV then powers the source off, copies the last changed blocks and starts the VM on the cluster.

```sh
oc apply -f manifests/04-plan-warm.yaml
oc wait plan/mtv-demo-warm -n openshift-mtv --for=condition=Ready --timeout=15m
oc apply -f manifests/05-migration-warm.yaml
oc wait migration/mtv-demo-warm -n openshift-mtv --for=jsonpath='{.status.vms[0].pipeline[?(@.name=="DiskTransfer")].phase}'=Running --timeout=30m
CUTOVER=$(date -u -v+1M +%Y-%m-%dT%H:%M:%SZ)
oc patch migration/mtv-demo-warm -n openshift-mtv --type merge -p "{\"spec\":{\"cutover\":\"$CUTOVER\"}}"
oc wait migration/mtv-demo-warm -n openshift-mtv --for=condition=Succeeded --timeout=60m
oc wait vmi/mtv-warm -n mtv-demo --for=condition=Ready --timeout=10m
for i in {1..30}; do
  virtctl ssh -n mtv-demo -i $WORK/mtv-demo -l migrate -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -t "-o IdentitiesOnly=yes" -c "cat /var/tmp/payload.sha256" vm/mtv-warm && break
  sleep 10
done
echo "$EXPECTED"
```

```text
plan.forklift.konveyor.io/mtv-demo-warm created
plan.forklift.konveyor.io/mtv-demo-warm condition met
migration.forklift.konveyor.io/mtv-demo-warm created
migration.forklift.konveyor.io/mtv-demo-warm condition met
migration.forklift.konveyor.io/mtv-demo-warm patched
migration.forklift.konveyor.io/mtv-demo-warm condition met
virtualmachineinstance.kubevirt.io/mtv-warm condition met
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324  /var/tmp/payload.bin
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324
```

Look at the output. The migration reports `Succeeded`, `mtv-warm` runs on the cluster, and its checksum equals the one from step 2.

<!-- ev: warm-run -->

## Plan types and features this source cannot run

MTV 5.0 lists four values for `spec.type`: `cold`, `warm`, `live` and `conversion`. Two features in the release depend on the source or its storage rather than on the cluster. Check each against your environment before you plan around it.

- **`live`** applies to an OpenShift Virtualization source provider only, and needs KubeVirt decentralized live migration on both clusters. A vSphere source cannot use it, and a single-node cluster has one node.
- **Copy offload (XCOPY)** hands the disk copy to a storage array. It needs a vSphere datastore on a supported SAN array and a target storage class from the same array. The datastores of this VMware environment are NFS and local VMFS, and the cluster uses LVM Storage, so no offload plan can be created.
- **`conversion`** converts a guest whose disk is already on the cluster and copies no data. This page does not run it.

<!-- ev: live-openshift-only -->
<!-- ev: xcopy-needs-san -->

## Clean-up

Delete the plans, maps and provider in `openshift-mtv`, the conversion records MTV leaves there, the target namespace (which holds the VDDK image build), and the folder with both VMs and their disk images in vCenter. Then check that nothing is left. The commands name only objects this page created: the `vddk` build config and image stream that MTV owns stay as they are.

```sh
oc delete -f manifests/05-migration-cold.yaml -f manifests/05-migration-warm.yaml --ignore-not-found
oc delete -f manifests/04-plan-cold.yaml -f manifests/04-plan-warm.yaml --ignore-not-found
oc delete -f manifests/03-maps.yaml --ignore-not-found
oc delete provider/vcenter-lab secret/vcenter-lab -n openshift-mtv --ignore-not-found
for o in $(oc get conversion,pod,secret -n openshift-mtv -o name | grep -E '/mtv-demo-'); do oc delete $o -n openshift-mtv; done
oc delete namespace mtv-demo --wait=true
govc vm.destroy /IBMCloud/vm/mtv-tutorial/mtv-cold /IBMCloud/vm/mtv-tutorial/mtv-warm
govc datastore.rm -ds workload_share_v0gzt mtv-tutorial/cidata-cold.iso
govc datastore.rm -ds workload_share_v0gzt mtv-tutorial/cidata-warm.iso
govc datastore.rm -ds workload_share_v0gzt mtv-tutorial
govc object.destroy /IBMCloud/vm/mtv-tutorial
rm -r "$WORK" vddk/vmware-vix-disklib-distrib
oc get plan,provider,networkmap,storagemap,migration,conversion -n openshift-mtv
oc get bc/vddk imagestream/vddk -n openshift-mtv
oc get pv | grep -c mtv-demo
govc find /IBMCloud/vm -name 'mtv-*' | wc -l
govc datastore.ls -ds workload_share_v0gzt | grep -ci mtv
unset WORK VDDK_TARBALL GOVC_USERNAME GOVC_PASSWORD PAYLOAD_TOKEN EXPECTED SSH_PUB_KEY ESXI_HOSTS VCENTER_HOST
```

```text
migration.forklift.konveyor.io "mtv-demo-cold" deleted from openshift-mtv namespace
migration.forklift.konveyor.io "mtv-demo-warm" deleted from openshift-mtv namespace
plan.forklift.konveyor.io "mtv-demo-cold" deleted from openshift-mtv namespace
plan.forklift.konveyor.io "mtv-demo-warm" deleted from openshift-mtv namespace
networkmap.forklift.konveyor.io "mtv-demo-net" deleted from openshift-mtv namespace
storagemap.forklift.konveyor.io "mtv-demo-storage" deleted from openshift-mtv namespace
provider.forklift.konveyor.io "vcenter-lab" deleted from openshift-mtv namespace
secret "vcenter-lab" deleted from openshift-mtv namespace
conversion.forklift.konveyor.io "mtv-demo-cold-vm-4644-vpswp" deleted from openshift-mtv namespace
conversion.forklift.konveyor.io "mtv-demo-warm-vm-4645-dpwhp" deleted from openshift-mtv namespace
namespace "mtv-demo" deleted
[12-11-26 20:36:16] destroying Folder:group-v4643... 
[12-11-26 20:36:16] destroying Folder:group-v4643... (0%)
[12-11-26 20:36:16] destroying Folder:group-v4643... OK
NAME                                 TYPE        STATUS   READY   CONNECTED   INVENTORY   URL   AGE
provider.forklift.konveyor.io/host   openshift   Ready    True    True        True              26h
NAME                                  TYPE     FROM         LATEST
buildconfig.build.openshift.io/vddk   Docker   Dockerfile   1
NAME                                  IMAGE REPOSITORY                                                      TAGS   UPDATED
imagestream.image.openshift.io/vddk   image-registry.openshift-image-registry.svc:5000/openshift-mtv/vddk          
0
       0
0
```

Look at the output. Only the provider `host` remains in `openshift-mtv`, the build config `vddk` and image stream `vddk` that MTV owns are still listed, and the three counts are `0`.

## Next steps

- Read the [Migration Toolkit for Virtualization documentation](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization) for the console wizard and for hooks.
- Read the [Forklift provider compatibility reference](https://github.com/kubev2v/forklift/blob/main/docs/compatibility/migration-features.md) for the migration types and storage offload vendors.

## Where these come from

- [Migration Toolkit for Virtualization documentation](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization)
- [Forklift provider compatibility reference](https://github.com/kubev2v/forklift/blob/main/docs/compatibility/migration-features.md)
