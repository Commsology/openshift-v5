# Read changed blocks from ODF VM disk snapshots

<!-- evidence: executed where=odf-mzr1 date=2026-11-14 -->

Turn on changed block tracking in ODF, snapshot a VM disk twice, read the changed blocks, and build a full and an incremental backup from them.

Time: 90 minutes

By the end of this tutorial you will have:

- a `SnapshotMetadataService` for the Ceph RBD driver of OpenShift Data Foundation 4.22 on OpenShift 5.0, served by a `csi-snapshot-metadata` sidecar;
- the allocated blocks of one snapshot and the changed blocks between two snapshots of a VM data disk, read with `GetMetadataAllocated` and `GetMetadataDelta`;
- a full backup that copies only allocated blocks and an incremental backup that copies only changed blocks;
- a rebuilt second snapshot whose checksum matches the real one;
- a cluster with everything this tutorial created removed.

![Namespace openshift-storage holds the Ceph RBD controller pod, the new csi-snapshot-metadata sidecar, and the new SnapshotMetadataService and Service. Namespace cbt-csi-demo holds the new client pod that sends gRPC calls to the service, a VM with a 4 GiB data disk, two snapshots of that disk, two volumes copied from the snapshots, a backup pod and a backup-target volume.](images/csi-changed-block-tracking.drawio.svg)

[Download the diagram](images/csi-changed-block-tracking.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The `SnapshotMetadataService` and the Service that tell clients where the changed block service runs (steps 2 and 3).
2. The `csi-snapshot-metadata` sidecar that the ODF operator adds to the Ceph RBD controller pod (step 3).
3. A VM `cbt-vm` with a 4 GiB data disk (step 4).
4. Two snapshots of the data disk, `data-snap-1` and `data-snap-2` (step 4).
5. The pod `cbt-client`, which sends the two changed block calls over gRPC (step 5).
6. Two volumes, `snap1-copy` and `snap2-copy`, created from the snapshots so the backup tool can read the data (step 6).
7. The pod `backup`, which runs `backup.py` (step 6).
8. The volume `backup-target`, which holds the full and incremental backup files (step 6).

## Terms used in this page

- **Changed block tracking (CBT)**: a way for a backup application to ask which blocks of a volume changed between two snapshots. Red Hat describes it as enabling "compatible backup applications to identify block ranges that changed between two snapshots of the same underlying CSI block-storage volume" ([OpenShift 5.0 storage](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#overview-of-changed-block-tracking)). <!-- ev: cbt-definition -->
- **SnapshotMetadataService**: a cluster-scoped object that tells a client where a storage driver's changed block service runs and which certificate authority signs it. There is one per driver, named after the driver.
- **Sidecar**: a container that runs next to the driver in its controller pod. The `csi-snapshot-metadata` sidecar answers the changed block calls.
- **Allocated blocks**: the ranges of a snapshot that hold data written at some time.
- **Delta**: the ranges that changed between a base snapshot and a later target snapshot.
- **Snapshot handle**: the storage driver's own ID for a snapshot, kept in `status.snapshotHandle` of the `VolumeSnapshotContent` object. The delta call names the base snapshot by this ID.
- **OpenShift Data Foundation (ODF)**: the Red Hat storage add-on. Red Hat lists changed block tracking as a Technology Preview feature, and for ODF only with Ceph RBD ([OpenShift 5.0 storage](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#overview-of-changed-block-tracking)). <!-- ev: cbt-tech-preview -->

## Before you begin

You need:

- `oc` logged in as a cluster administrator to a three-node OpenShift 5.0 cluster with OpenShift Data Foundation 4.22 and OpenShift Virtualization 5.0 installed. The nodes meet ODF's sizing for a compact cluster. The guide [Deploy multi-zone OpenShift on IBM Cloud VPC](https://www.commsology.com/guides/vpc-unmanaged-ocp/docs/guides/deploy-multi-zone-openshift-on-ibm-cloud-vpc/) builds one when you set `control_node_type = "vsi"`.
- `virtctl` 1.9 or later, `envsubst`, `ssh` and `ssh-keygen` on your workstation.
- Nodes that can pull `quay.io/containerdisks/fedora` and `registry.access.redhat.com/ubi9/python-311`, and a workstation that can read `raw.githubusercontent.com`.

The VM keeps its root disk in a container disk, so the tutorial needs no default storage class. The tutorial changes the Ceph RBD `Driver` object, adds a custom resource definition and restarts the ODF controller pods. The clean-up step undoes each change. Run the commands from `tutorials/csi-changed-block-tracking`. Download the files for this tutorial from this page: [openshift-v5-csi-changed-block-tracking.tar.gz](../../openshift-v5-csi-changed-block-tracking.tar.gz). Unpack it and run the commands from the folder it makes.

Red Hat's own article on this feature takes a different route ([How to use Changed Block Tracking (Tech Preview) in OpenShift 5.0](https://access.redhat.com/solutions/7146879), subscriber login needed). It sets the `TechPreviewNoUpgrade` feature set, which creates the `SnapshotMetadataService` definition but stops the cluster from ever being updated, and it uses the community `csi-driver-host-path` driver, because it says no CSI driver in OpenShift 5.0 supports the capability by default. This tutorial leaves the feature set alone and uses the ODF Ceph RBD driver, so the cluster stays updatable. <!-- ev: redhat-kcs-route -->

## Step 1: Check the start state

Look at the ODF version, whether the `SnapshotMetadataService` definition exists, the containers in the RBD controller pod, and the features of the RBD virtualization storage class.

```sh
oc get csv -n openshift-storage -o custom-columns=NAME:.metadata.name,PHASE:.status.phase | grep -E 'odf-operator|cephcsi-operator'
oc get crd snapshotmetadataservices.cbt.storage.k8s.io
oc get deploy openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{" "}{end}{"\n"}'
oc get sc ocs-storagecluster-ceph-rbd-virtualization -o jsonpath='{.parameters.imageFeatures}{"\n"}'
oc logs deploy/openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage -c csi-rbdplugin | grep -m1 SNAPSHOT_METADATA_SERVICE | cut -c1-200
```

```text
cephcsi-operator.v4.22.7-rhodf                    Succeeded
odf-operator.v4.22.7-rhodf                        Succeeded
Error from server (NotFound): customresourcedefinitions.apiextensions.k8s.io "snapshotmetadataservices.cbt.storage.k8s.io" not found
csi-rbdplugin csi-provisioner csi-resizer csi-attacher csi-snapshotter csi-addons csi-omap-generator log-rotator 
layering,deep-flatten,exclusive-lock,object-map,fast-diff
Found 2 pods, using pod/openshift-storage.rbd.csi.ceph.com-ctrlplugin-68bcb96dcd-tvhvx
I1114 13:54:51.198003       1 utils.go:372] ID: 3 GRPC response: {"capabilities":[{"service":{"type":"CONTROLLER_SERVICE"}},{"volume_expansion":{"type":"ONLINE"}},{"service":{"type":"VOLUME_ACCESSIBIL
```

Look at the output. The definition does not exist and the controller pod has eight containers, none of them a snapshot metadata sidecar. The RBD plugin lists `SNAPSHOT_METADATA_SERVICE` among its capabilities, so the driver can answer the calls once a sidecar passes them on. The storage class creates images with `object-map` and `fast-diff`.

<!-- ev: start-state -->

## Step 2: Set up the service with the upstream definition

Install the definition from the upstream release `v1.1.0`, give the sidecar the cluster roles it needs, and create a Service. The Service carries the annotation `service.beta.openshift.io/serving-cert-secret-name`, so OpenShift issues a certificate for it. Then create the `SnapshotMetadataService` with the service CA as its trusted certificate authority, and add the certificate as a volume named `tls-key` to the RBD `Driver` object. The ceph-csi operator guide names that volume as the trigger for the sidecar ([ceph-csi operator guide](https://github.com/ceph/ceph-csi-operator/blob/main/docs/features/rbd-snapshot-metadata.md)). <!-- ev: operator-guide -->

Last, delete the ceph-csi operator pod. Its deployment starts a new one, which reads the new objects.

```sh
oc apply -f https://raw.githubusercontent.com/kubernetes-csi/external-snapshot-metadata/v1.1.0/client/config/crd/cbt.storage.k8s.io_snapshotmetadataservices.yaml
oc apply -f 01-rbac.yaml
oc apply -f 02-service.yaml
export SERVICE_CA_B64=$(oc get configmap openshift-service-ca.crt -n openshift-storage -o jsonpath='{.data.service-ca\.crt}' | base64 | tr -d '\n')
envsubst '${SERVICE_CA_B64}' < 03-snapshotmetadataservice.yaml | oc apply -f -
oc patch drivers.csi.ceph.io openshift-storage.rbd.csi.ceph.com -n openshift-storage --type merge --patch-file 04-driver-patch.yaml
oc delete pod -l control-plane=ceph-csi-op-controller-manager -n openshift-storage
oc wait pod -l control-plane=ceph-csi-op-controller-manager -n openshift-storage --for=condition=Ready --timeout=3m
sleep 60
oc get deploy openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{" "}{end}{"\n"}'
oc get drivers.csi.ceph.io openshift-storage.rbd.csi.ceph.com -n openshift-storage -o jsonpath='{.spec.controllerPlugin.volumes[*].volume.name}{"\n"}'
oc get snapshotmetadataservices.v1beta1.cbt.storage.k8s.io
```

```text
customresourcedefinition.apiextensions.k8s.io/snapshotmetadataservices.cbt.storage.k8s.io created
clusterrole.rbac.authorization.k8s.io/external-snapshot-metadata-runner created
clusterrolebinding.rbac.authorization.k8s.io/ceph-csi-rbd-snapshot-metadata-runner created
service/csi-snapshot-metadata created
snapshotmetadataservice.cbt.storage.k8s.io/openshift-storage.rbd.csi.ceph.com created
driver.csi.ceph.io/openshift-storage.rbd.csi.ceph.com patched
pod "ceph-csi-controller-manager-9bd484b47-4ttvx" deleted from openshift-storage namespace
pod/ceph-csi-controller-manager-9bd484b47-s8mj9 condition met
csi-rbdplugin csi-provisioner csi-resizer csi-attacher csi-snapshotter csi-addons csi-omap-generator log-rotator
tls-key
NAME                                 AGE
openshift-storage.rbd.csi.ceph.com   73s
```

Look at the container list. It still has eight containers and no `csi-snapshot-metadata`. The `Driver` object has the `tls-key` volume and the `SnapshotMetadataService` exists, and the sidecar is not there. Step 3 fixes this.

<!-- ev: sidecar-not-added -->

## Step 3: Serve the definition as v1alpha1 too

The ODF 4.22 operator source asks for a `SnapshotMetadataService` of version `v1alpha1` before it adds the sidecar ([ceph-csi-operator, branch release-4.22](https://github.com/red-hat-storage/ceph-csi-operator/blob/release-4.22/internal/controller/driver_controller.go), function `hasSnapshotMetadataServiceCr`). <!-- ev: operator-source --> The upstream definition serves only `v1beta1`. The file `00-crd.yaml` is the upstream definition with a `v1alpha1` version added, with the same schema. Apply it, wait until the API serves `v1alpha1`, and restart the operator pod again.

```sh
oc apply -f 00-crd.yaml
oc get crd snapshotmetadataservices.cbt.storage.k8s.io -o jsonpath='{range .spec.versions[*]}{.name}{" served="}{.served}{" storage="}{.storage}{"\n"}{end}'
until oc get snapshotmetadataservices.v1alpha1.cbt.storage.k8s.io; do sleep 10; done
oc delete pod -l control-plane=ceph-csi-op-controller-manager -n openshift-storage
oc wait pod -l control-plane=ceph-csi-op-controller-manager -n openshift-storage --for=condition=Ready --timeout=3m
until oc get deploy openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage -o jsonpath='{.spec.template.spec.containers[*].name}' | grep -q csi-snapshot-metadata; do sleep 10; done
oc rollout status deployment/openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage --timeout=5m
oc get deploy openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{" "}{end}{"\n"}'
oc logs deploy/openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage -c csi-snapshot-metadata | grep -E 'CSI driver name|GRPC server started'
```

```text
customresourcedefinition.apiextensions.k8s.io/snapshotmetadataservices.cbt.storage.k8s.io configured
v1beta1 served=true storage=true
v1alpha1 served=true storage=false
NAME                                 AGE
openshift-storage.rbd.csi.ceph.com   76s
pod "ceph-csi-controller-manager-9bd484b47-s8mj9" deleted from openshift-storage namespace
pod/ceph-csi-controller-manager-9bd484b47-dg6kd condition met
deployment "openshift-storage.rbd.csi.ceph.com-ctrlplugin" successfully rolled out
csi-rbdplugin csi-provisioner csi-resizer csi-attacher csi-snapshotter csi-addons csi-omap-generator log-rotator csi-snapshot-metadata
Found 2 pods, using pod/openshift-storage.rbd.csi.ceph.com-ctrlplugin-7cf5dc4b9d-kgfdp
I1114 13:58:07.850382       1 sidecar.go:89] CSI driver name: "openshift-storage.rbd.csi.ceph.com"
I1114 13:58:07.850873       1 sidecar.go:277] GRPC server started listening on port 50051
```

Look at the output. The controller pod now has nine containers, the last one `csi-snapshot-metadata`, and its log says the gRPC server listens on port 50051. The `SnapshotMetadataService` created in step 2 shows through the `v1alpha1` API as well.

<!-- ev: sidecar-added -->

## Step 4: Create a VM and two snapshots

The VM boots from a Fedora container disk and has a blank 4 GiB data disk on `ocs-storagecluster-ceph-rbd-virtualization`, in block mode. Write 64 MiB of random data at the start of the data disk, take the first snapshot, write 16 MiB of random data 512 MiB into the disk, and take the second snapshot.

```sh
ssh-keygen -t ed25519 -N '' -f ~/.ssh/cbt-csi-demo
export SSH_PUB_KEY="$(cat ~/.ssh/cbt-csi-demo.pub)"
envsubst '${SSH_PUB_KEY}' < 05-vm.yaml | oc apply -f -
oc wait vm/cbt-vm -n cbt-csi-demo --for=condition=Ready --timeout=10m
vmssh() { virtctl ssh -n cbt-csi-demo -i ~/.ssh/cbt-csi-demo -l fedora -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$1" vm/cbt-vm; }
until vmssh 'ls -l /dev/disk/by-id | grep virtio-data' 2>/dev/null; do sleep 10; done
vmssh 'sudo dd if=/dev/urandom of=/dev/disk/by-id/virtio-data bs=1M count=64 oflag=direct status=none; echo wrote 64 MiB at offset 0'
oc apply -f 06-snapshot-1.yaml
oc wait volumesnapshot/data-snap-1 -n cbt-csi-demo --for=jsonpath='{.status.readyToUse}'=true --timeout=5m
vmssh 'sudo dd if=/dev/urandom of=/dev/disk/by-id/virtio-data bs=1M count=16 seek=512 oflag=direct status=none; echo wrote 16 MiB at offset 512 MiB'
oc apply -f 07-snapshot-2.yaml
oc wait volumesnapshot/data-snap-2 -n cbt-csi-demo --for=jsonpath='{.status.readyToUse}'=true --timeout=5m
oc get volumesnapshot -n cbt-csi-demo
```

```text
namespace/cbt-csi-demo created
datavolume.cdi.kubevirt.io/data created
virtualmachine.kubevirt.io/cbt-vm created
virtualmachine.kubevirt.io/cbt-vm condition met
lrwxrwxrwx. 1 root root 9 Nov 14 14:01 virtio-data -> ../../vdb
wrote 64 MiB at offset 0
volumesnapshot.snapshot.storage.k8s.io/data-snap-1 created
volumesnapshot.snapshot.storage.k8s.io/data-snap-1 condition met
wrote 16 MiB at offset 512 MiB
volumesnapshot.snapshot.storage.k8s.io/data-snap-2 created
volumesnapshot.snapshot.storage.k8s.io/data-snap-2 condition met
NAME          READYTOUSE   SOURCEPVC   SOURCESNAPSHOTCONTENT   RESTORESIZE   SNAPSHOTCLASS                            SNAPSHOTCONTENT                                    CREATIONTIME   AGE
data-snap-1   true         data                                4Gi           ocs-storagecluster-rbdplugin-snapclass   snapcontent-f27e72a2-24b4-4022-8e2c-4fcba26a62f5   6s             6s
data-snap-2   true         data                                4Gi           ocs-storagecluster-rbdplugin-snapclass   snapcontent-9f88fc15-6791-4c64-ac7a-572ad5c04b3a   2s             3s
```

Look at the last two lines. Both snapshots are ready on the 4 GiB volume.

## Step 5: Ask for the allocated and the changed blocks

Red Hat's guide says "CBT requires support from both the CSI driver and the backup application" ([OpenShift 5.0 storage](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#overview-of-changed-block-tracking)). <!-- ev: needs-client --> The file `cbt-client.py` is a small client for this tutorial. It builds the two gRPC requests by hand, sends them with curl over HTTP/2 to the service from step 2, and prints the ranges. The pod mounts a service account token whose audience is the driver name, the same value as `audience` in the `SnapshotMetadataService`. A role lets that service account read `VolumeSnapshot` objects in the namespace.

Start the client pod, ask for the allocated blocks of the first snapshot, then read the first snapshot's handle and ask for the blocks that changed between it and the second snapshot.

```sh
oc create configmap cbt-client-script -n cbt-csi-demo --from-file=cbt-client.py --from-file=backup.py
oc apply -f 08-client.yaml
oc wait pod/cbt-client -n cbt-csi-demo --for=condition=Ready --timeout=5m
oc exec -n cbt-csi-demo cbt-client -- python3 /scripts/cbt-client.py allocated cbt-csi-demo data-snap-1
export HANDLE1=$(oc get volumesnapshotcontent $(oc get volumesnapshot data-snap-1 -n cbt-csi-demo -o jsonpath='{.status.boundVolumeSnapshotContentName}') -o jsonpath='{.status.snapshotHandle}')
oc exec -n cbt-csi-demo cbt-client -- python3 /scripts/cbt-client.py delta cbt-csi-demo $HANDLE1 data-snap-2
```

```text
configmap/cbt-client-script created
serviceaccount/cbt-client created
role.rbac.authorization.k8s.io/cbt-client created
rolebinding.rbac.authorization.k8s.io/cbt-client created
pod/cbt-client condition met
{"method": "GetMetadataAllocated", "volume_capacity_bytes": 4294967296, "ranges": 16, "bytes": 67108864}
offset=0 (0 MiB) size=4194304 (4 MiB)
offset=4194304 (4 MiB) size=4194304 (4 MiB)
offset=8388608 (8 MiB) size=4194304 (4 MiB)
offset=12582912 (12 MiB) size=4194304 (4 MiB)
offset=16777216 (16 MiB) size=4194304 (4 MiB)
offset=20971520 (20 MiB) size=4194304 (4 MiB)
offset=25165824 (24 MiB) size=4194304 (4 MiB)
offset=29360128 (28 MiB) size=4194304 (4 MiB)
offset=33554432 (32 MiB) size=4194304 (4 MiB)
offset=37748736 (36 MiB) size=4194304 (4 MiB)
offset=41943040 (40 MiB) size=4194304 (4 MiB)
offset=46137344 (44 MiB) size=4194304 (4 MiB)
offset=50331648 (48 MiB) size=4194304 (4 MiB)
offset=54525952 (52 MiB) size=4194304 (4 MiB)
offset=58720256 (56 MiB) size=4194304 (4 MiB)
offset=62914560 (60 MiB) size=4194304 (4 MiB)
{"method": "GetMetadataDelta", "volume_capacity_bytes": 4294967296, "ranges": 4, "bytes": 16777216}
offset=536870912 (512 MiB) size=4194304 (4 MiB)
offset=541065216 (516 MiB) size=4194304 (4 MiB)
offset=545259520 (520 MiB) size=4194304 (4 MiB)
offset=549453824 (524 MiB) size=4194304 (4 MiB)
```

Look at the output. The first snapshot has 16 allocated ranges of 4 MiB: 64 MiB of a 4 GiB volume, which is the data written in step 4. The delta between the two snapshots has four ranges of 4 MiB from 512 MiB to 528 MiB: the 16 MiB written after the first snapshot. Every range is 4 MiB.

<!-- ev: allocated-blocks -->
<!-- ev: delta-blocks -->

## Step 6: Build a full and an incremental backup

`backup.py` is a small backup tool built on those calls. A snapshot is only metadata, so the tool reads the data from copies of the snapshots: `09-backup.yaml` creates two block volumes from the snapshots and a pod that mounts them as devices, together with a volume for the backup files. The full backup copies only the allocated ranges of the first snapshot into a sparse file. The incremental backup copies only the changed ranges of the second snapshot. The restore step copies the full file, applies the incremental ranges to it, and compares its SHA-256 checksum with the checksum of the whole second snapshot.

```sh
oc apply -f 09-backup.yaml
oc wait pod/backup -n cbt-csi-demo --for=condition=Ready --timeout=5m
oc exec -n cbt-csi-demo backup -- python3 /scripts/backup.py full cbt-csi-demo data-snap-1 /dev/snap1
oc exec -n cbt-csi-demo backup -- python3 /scripts/backup.py incr cbt-csi-demo $HANDLE1 data-snap-2 /dev/snap2
oc exec -n cbt-csi-demo backup -- python3 /scripts/backup.py restore /dev/snap2
```

```text
persistentvolumeclaim/snap1-copy created
persistentvolumeclaim/snap2-copy created
persistentvolumeclaim/backup-target created
pod/backup created
pod/backup condition met
{"backup": "full", "ranges": 16, "bytes_read": 67108864, "volume_bytes": 4294967296, "bytes_allocated_on_disk": 67108864}
{"backup": "incremental", "ranges": 4, "bytes_read": 16777216, "volume_bytes": 4294967296, "file_bytes": 16777280}
{"restored_sha256": "dcbfa3e11d00e94ecf83cb2da191f6915ab11a8215fe7a4b4f8d279b9b983af8", "latest_snapshot_sha256": "dcbfa3e11d00e94ecf83cb2da191f6915ab11a8215fe7a4b4f8d279b9b983af8"}
```

Look at the output. The full backup read 64 MiB of a 4 GiB volume and used 64 MiB on disk. The incremental backup read 16 MiB and its file is 16 MiB plus 64 bytes of headers. The two checksums in the last line are equal: the full backup with the incremental ranges applied is byte for byte the second snapshot.

<!-- ev: backup-restore -->

## Clean-up

Delete the demo namespace, then undo the cluster changes in reverse order: remove the `tls-key` volume from the `Driver` object, the `SnapshotMetadataService`, the Service and its certificate, the cluster role and binding, and the definition. Restart the operator pod. After a first clean-up, the sidecar was still in the controller pod and failed to start without its certificate. <!-- ev: sidecar-persists --> Delete the controller deployment, and the operator creates it again without the sidecar.

```sh
oc delete namespace cbt-csi-demo --wait=true
rm -f ~/.ssh/cbt-csi-demo ~/.ssh/cbt-csi-demo.pub
unset SSH_PUB_KEY SERVICE_CA_B64 HANDLE1
unset -f vmssh
oc patch drivers.csi.ceph.io openshift-storage.rbd.csi.ceph.com -n openshift-storage --type merge -p '{"spec":{"controllerPlugin":{"volumes":null}}}'
oc delete snapshotmetadataservices.v1beta1.cbt.storage.k8s.io openshift-storage.rbd.csi.ceph.com
oc delete service csi-snapshot-metadata -n openshift-storage
oc delete clusterrolebinding ceph-csi-rbd-snapshot-metadata-runner
oc delete clusterrole external-snapshot-metadata-runner
oc delete crd snapshotmetadataservices.cbt.storage.k8s.io
oc delete pod -l control-plane=ceph-csi-op-controller-manager -n openshift-storage
oc wait pod -l control-plane=ceph-csi-op-controller-manager -n openshift-storage --for=condition=Ready --timeout=3m
oc delete deployment openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage
sleep 60
oc get deploy openshift-storage.rbd.csi.ceph.com-ctrlplugin -n openshift-storage -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{" "}{end}{"\n"}'
oc get pods -n openshift-storage | grep rbd.csi.ceph.com-ctrlplugin
oc get crd snapshotmetadataservices.cbt.storage.k8s.io
oc get pv | grep cbt-csi-demo
oc get volumesnapshotcontent
```

```text
namespace "cbt-csi-demo" deleted
csi-rbdplugin csi-provisioner csi-resizer csi-attacher csi-snapshotter csi-addons csi-omap-generator log-rotator 
openshift-storage.rbd.csi.ceph.com-ctrlplugin-68bcb96dcd-w5lm6    8/8     Running     0              55s
openshift-storage.rbd.csi.ceph.com-ctrlplugin-68bcb96dcd-xdwdg    8/8     Running     0              55s
Error from server (NotFound): customresourcedefinitions.apiextensions.k8s.io "snapshotmetadataservices.cbt.storage.k8s.io" not found
No resources found
```

Look at the output. The controller pod is back to eight containers, the definition is gone, and no volume or snapshot content of the tutorial is left.

<!-- ev: cleanup-cbt -->

## Next steps

- Read the [Red Hat overview of changed block tracking](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#overview-of-changed-block-tracking) and the Red Hat Knowledgebase article it links, "How to use Changed Block Tracking (Tech Preview) in OpenShift 5.0".
- To back up a running VM without storage driver support, see [Run incremental VM backups in OpenShift Virtualization](../incremental-vm-backup/README.md).

## Where these come from

- [OpenShift 5.0 storage: overview of changed block tracking](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/storage/index#overview-of-changed-block-tracking)
- [How to use Changed Block Tracking (Tech Preview) in OpenShift 5.0](https://access.redhat.com/solutions/7146879) (subscriber login needed)
- [ceph-csi operator guide for RBD snapshot metadata](https://github.com/ceph/ceph-csi-operator/blob/main/docs/features/rbd-snapshot-metadata.md)
- [ceph-csi-operator, branch release-4.22, driver_controller.go](https://github.com/red-hat-storage/ceph-csi-operator/blob/release-4.22/internal/controller/driver_controller.go)
- [Upstream SnapshotMetadataService definition, external-snapshot-metadata v1.1.0](https://raw.githubusercontent.com/kubernetes-csi/external-snapshot-metadata/v1.1.0/client/config/crd/cbt.storage.k8s.io_snapshotmetadataservices.yaml)
- [Deploy multi-zone OpenShift on IBM Cloud VPC](https://www.commsology.com/guides/vpc-unmanaged-ocp/docs/guides/deploy-multi-zone-openshift-on-ibm-cloud-vpc/)
