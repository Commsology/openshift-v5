# Load VDDK into MTV 5.0 and migrate with and without it

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Upload the VMware VDDK archive to MTV 5.0 from the console, migrate a VM cold with and without VDDK on OpenShift, and compare time and checksum.

Time: 3 hours

By the end of this tutorial you will have:

- a VDDK image that the provider wizard built in the cluster from an uploaded archive
- a cold migration with VDDK whose checksum matches the one computed before the move
- a cold migration with no VDDK image, and its duration compared with the VDDK run
- a reason why warm migration needs VDDK
- a cold migration through the copy appliance, which Red Hat does not document for MTV 5.0, run on a throwaway VM and removed
- a clean-up that returns the MTV-owned `vddk` objects and every other object the page changed to their earlier state

![Three paths side by side, top to bottom: a VMware environment with vCenter and three source VMs, one of them behind a copy appliance; the namespace openshift-mtv with the VDDK image and three providers; and the namespace mtv-vddk-demo with the PVCs and migrated VMs. The provider with the VDDK image reads disks on port 902 and took 142 seconds; the provider without it reads over HTTPS from the datastore browser and took 1523 seconds; the appliance provider took 311 seconds.](images/mtv-vsphere-vddk.drawio.svg)

[Download the diagram](images/mtv-vsphere-vddk.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels were already there.

1. The three source VMs `vddk-up-cold`, `novddk-cold` and `appl-cold` in vCenter (step 2).
2. The VDDK image that the console upload builds with the build config `vddk` (step 3).
3. The provider `vcenter-vddk`, created by the same wizard with the VDDK image (steps 3 and 4).
4. The provider `vcenter-novddk`, with no VDDK image (steps 5 and 6).
5. The copy appliance and the provider `vcenter-appliance`, in the unsupported section.
6. The PVCs and migrated VMs in `mtv-vddk-demo`, with the duration of each cold migration (see Measured times).

## Terms used in this page

- **Migration Toolkit for Virtualization (MTV)**: the operator, based on the Forklift project, that copies VMs from another platform into OpenShift Virtualization.
- **Provider**: the resource that holds the address and credentials of the source (here vCenter) or the target.
- **Plan**: the resource that names the VMs to move, the maps to use and the migration type in `spec.type`.
- **VDDK**: the Virtual Disk Development Kit, the VMware library that MTV uses to read disks from ESXi. Warm migration needs it.
- **VDDK init image**: a container image that holds the VDDK files. MTV runs it in migration pods so they can read disks. The provider field `vddkInitImage` names it.
- **Copy appliance**: a helper VM that MTV clones in vCenter, attaches the source disks to, and serves over the network. Migration pods read the disks from it instead of through VDDK.
- **Cold migration**: the source VM is powered off and its disks are copied once.
- **Warm migration**: the source VM keeps running while MTV copies changed blocks in repeated passes.

## Before you begin

You need:

- `oc` logged in to your single-node OpenShift 5.0 cluster as a cluster administrator, with MTV 5.0 installed in `openshift-mtv`, and the OpenShift web console open in a browser.
- `virtctl` 1.9 or later, `govc`, `envsubst`, `openssl`, `ssh-keygen`, `python3` and `hdiutil` (macOS) on your workstation.
- Network access from your workstation to the vCenter of the VMware environment, and a vCenter account that can create VMs in one folder, import an OVF and attach existing disks. The copy appliance section needs the last two.
- A route from the cluster's VPC to that VMware environment, as in the [MTV vSphere tutorial](../mtv-vsphere/README.md).
- The VDDK 9.0.0 tarball `VMware-vix-disklib-9.0.0.x86_64.tar.gz` from the Broadcom developer portal. Broadcom requires a login, so the page cannot download it for you. Step 3 unpacks it, makes its files readable and packs it again before the upload.
- Outbound internet access from the source VMs, which install VMware Tools at first boot, and from the cluster, which pulls the build base image and, in the copy appliance section, images from `registry.redhat.io`.
- About 60 GiB free in the `lvms-vg1` thin pool and 60 GiB in the vCenter datastore. The tutorial creates no IBM Cloud resources.

**This page uses objects that the MTV operator owns.** The console upload builds the archive into the build config `vddk` and the image stream `vddk` in `openshift-mtv`, which the `ForkliftController` manages. The page records their state first, adds one build and one image tag, and the clean-up removes only what the page added.

Set the connection values once. Replace each value in angle brackets with the one for your environment. The password stays in your shell and is never written to a file.

```sh
export GOVC_URL=<vcenter host name>
export GOVC_USERNAME=<vcenter user>
export GOVC_PASSWORD=<vcenter password>
export GOVC_INSECURE=1
export VCENTER_HOST=$GOVC_URL
export ESXI_HOSTS="<esxi host 1> <esxi host 2> <esxi host 3>"
export WORK="$(mktemp -d)"
```

Loading the credentials can leave other `GOVC_` defaults in your shell. A leftover default sends clones to the wrong resource pool, so clear them:

```sh
unset GOVC_RESOURCE_POOL GOVC_DATACENTER GOVC_FOLDER GOVC_NETWORK GOVC_CLUSTER
```

`WORK` is a temporary folder for the SSH key, the cloud-init images and the before-state record. The clean-up removes it.

The commands and manifests use the datacenter `IBMCloud`, the template `/IBMCloud/vm/perf-test/fedora-cloud-template`, the datastore `workload_share_v0gzt` and the network `perf-test-segment`. Replace each with yours.

Run the commands from `tutorials/mtv-vsphere-vddk`. Download the files for this tutorial from this page: [openshift-v5-mtv-vsphere-vddk.tar.gz](../../openshift-v5-mtv-vsphere-vddk.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Record the start state and check the network

Record the state of the MTV-owned objects, so the clean-up can compare against it. Then run a pod that resolves the vCenter and ESXi names with the cluster's DNS and opens the ports MTV uses: 443 on vCenter, and 443 and 902 on each ESXi host.

```sh
scripts/vddk-state.sh | tee $WORK/vddk-before.txt
oc get provider,plan,migration -n openshift-mtv
envsubst '$VCENTER_HOST $ESXI_HOSTS' < manifests/01-netcheck.yaml | oc apply -f -
oc wait pod/netcheck -n mtv-vddk-netcheck --for=jsonpath='{.status.phase}'=Succeeded --timeout=3m
oc logs netcheck -n mtv-vddk-netcheck
oc delete namespace mtv-vddk-netcheck --wait=true
```

```text
build-counter: 3
bc-spec-sha: 4874c1b92963bed009aad35d65ad1a7dd8d478fdb0754f3c85bf98b133a4258e
is-spec-tags: [{"annotations":null,"generation":6,"importPolicy":{"importMode":"Legacy"},"name":"latest","referencePolicy":{"type":"Source"}}]
is-status-tags: 
builds: 
image-streams: imagestream.image.openshift.io/vddk 
feature_copy_appliance: false
NAME                                 TYPE        STATUS   READY   CONNECTED   INVENTORY   URL   AGE
provider.forklift.konveyor.io/host   openshift   Ready    True    True        True              38h
OPEN   vcenter.example.com:443
OPEN   esx000.example.com:443
OPEN   esx000.example.com:902
OPEN   esx001.example.com:443
OPEN   esx001.example.com:902
OPEN   esx002.example.com:443
OPEN   esx002.example.com:902
```

Look at the state record. The build counter and the image stream generation vary per cluster: the run behind this page started at 3 and 6. `is-status-tags` and `builds` are empty, and `feature_copy_appliance` is `false`. Only the provider `host` exists. Every network line starts with `OPEN`: seven lines, one for vCenter and two for each ESXi host. A `FAILED` line on a name means the cluster's DNS does not answer the VMware zone. A `FAILED` line on a port means the route or a firewall blocks it.

<!-- ev: start-state-network -->

## Step 2: Create the three source VMs

Create a folder in vCenter and clone the Fedora cloud template three times with cloud-init. At first boot each guest installs VMware Tools and writes a 64 MiB file from a token. Compute the expected checksum of that file on your workstation first, before any VM exists. The VMs are `vddk-up-cold` (migrated with VDDK), `novddk-cold` (migrated without VDDK) and `appl-cold` (migrated through the copy appliance). Each VM is migrated once, so each migration starts from a source that no other migration touched.

```sh
ssh-keygen -t ed25519 -N '' -f $WORK/mtv-demo -q
export SSH_PUB_KEY="$(cat $WORK/mtv-demo.pub)"
export PAYLOAD_TOKEN=mtv-demo-token
EXPECTED=$(openssl enc -aes-256-ctr -md sha256 -pass pass:$PAYLOAD_TOKEN -nosalt < <(head -c 67108864 /dev/zero) 2>/dev/null | shasum -a 256 | cut -d' ' -f1)
echo "$EXPECTED"
govc folder.create /IBMCloud/vm/mtv-vddk-tutorial
for k in vddk-up-cold novddk-cold appl-cold; do scripts/create-vm.sh $k on; done
for k in vddk-up-cold novddk-cold appl-cold; do
  until [ "$(govc object.collect -s /IBMCloud/vm/mtv-vddk-tutorial/$k guest.toolsRunningStatus)" = guestToolsRunning ]; do sleep 10; done
  govc vm.power -s /IBMCloud/vm/mtv-vddk-tutorial/$k
  govc object.collect -s /IBMCloud/vm/mtv-vddk-tutorial/$k -runtime.powerState poweredOff
  govc device.remove -vm /IBMCloud/vm/mtv-vddk-tutorial/$k cdrom-3000
done
govc vm.info "/IBMCloud/vm/mtv-vddk-tutorial/*" | grep -E "Name|Power state"
```

```text
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324
Name:           appl-cold
  Power state:  poweredOff
Name:           novddk-cold
  Power state:  poweredOff
Name:           vddk-up-cold
  Power state:  poweredOff
```

Look at the output. The first line is the SHA-256 checksum to match later. The three VMs are `poweredOff`. A cold migration reads a powered-off VM and MTV expects no CD drive on it, so the loop removed the drive after VMware Tools reported running. Quote the `*` in a path: zsh stops with "no matches found" on an unquoted glob. `create-vm.sh` replaces a cloud-init image that is already on the datastore.

<!-- ev: source-vms -->

## Step 3: Upload the VDDK archive in the console

The provider wizard in the console accepts the VDDK tarball, builds an image from it inside the cluster and fills the VDDK init image field. The VDDK section also has a **Skip VDDK setup** option, which creates a provider with no VDDK image. This page does not use it: step 5 builds the provider with no VDDK image from a manifest.

The files in the Broadcom archive have mode 0640, and the in-cluster build keeps the modes. The init container runs as a non-root user and cannot read files like that, so the plan fails with a `VDDKInvalid` condition. Unpack the archive, make every file readable and pack it again, then upload the new tarball. Set `VDDK_TARBALL` to the path of the Broadcom download. The build runs in the build config `vddk` in `openshift-mtv`. The same wizard creates the provider, so this step creates the provider `vcenter-vddk` as well.

<!-- ev: defect-modes -->

```sh
export VDDK_TARBALL=<path to VMware-vix-disklib-9.0.0.x86_64.tar.gz>
mkdir $WORK/vddk
tar -xzf "$VDDK_TARBALL" -C $WORK/vddk
chmod -R a+rX $WORK/vddk/vmware-vix-disklib-distrib
tar -czf $WORK/vmware-vix-disklib-9.0.0.tar.gz -C $WORK/vddk vmware-vix-disklib-distrib
ls -l $WORK/vmware-vix-disklib-9.0.0.tar.gz
```

```text
-rw-r--r--  1 user  wheel  32458943 Nov 13 08:35 /tmp/tmp.XXXXXXXX/vmware-vix-disklib-9.0.0.tar.gz
```

Red Hat documents the upload option in the [MTV 5.0 planning guide](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index). MTV also accepts the same upload through an inventory service endpoint that Red Hat does not document, so this page uses the console only.

1. In the console, open **Migration for Virtualization** > **Providers** and click **Create provider**.

   ![The Providers list in the console with only the host provider and the Create provider button at the top right](images/vddk-provider-list.png)

2. Choose the project `openshift-mtv` and the provider type **VMware**. Enter `vcenter-vddk` in **Provider name**, `https://<vcenter host name>/sdk` in **API endpoint URL**, the vCenter user name and password. Paste the vCenter certificate, which `govc about.cert -show` prints, into the certificate field.

   ![The Create provider form with project openshift-mtv, type VMware vSphere, name vcenter-vddk and the vCenter endpoint URL filled in](images/vddk-provider-details.png)

3. In the VDDK section, choose **Upload a VDDK archive to generate the image URL**, click **Browse**, select `$WORK/vmware-vix-disklib-9.0.0.tar.gz` (the tarball from the previous command) and click **Upload**. The wizard shows no image URL box. The build starts in the cluster when the upload ends. Leave the **async IO Optimization** checkbox cleared.

   ![The VDDK setup section with Upload a VDDK archive selected, the file vmware-vix-disklib-9.0.0.tar.gz chosen and the Upload button below it](images/vddk-upload.png)

4. Leave the page open until the upload finishes, then click **Create provider**. The console returns to the Providers list, where `vcenter-vddk` appears next to `host`.

   ![The Providers list showing the host provider and the new VMware provider vcenter-vddk, both Ready, with 79 VMs on vcenter-vddk](images/vddk-provider-created.png)

To replace the archive later, for example with a repacked one, open the provider's details page and use **VDDK init image** > edit > **Upload**. A new upload runs a new build.

Now watch the build and read the image it produced. The loop stops when the build has a completion time.

```sh
until oc get build -n openshift-mtv -l openshift.io/build-config.name=vddk -o name | grep -q .; do sleep 5; done
until [ -n "$(oc get build -n openshift-mtv -l openshift.io/build-config.name=vddk -o jsonpath='{.items[0].status.completionTimestamp}')" ]; do sleep 10; done
oc get build -n openshift-mtv -l openshift.io/build-config.name=vddk
oc get is vddk -n openshift-mtv
oc get provider vcenter-vddk -n openshift-mtv -o jsonpath='{.spec.settings.vddkInitImage}{"\n"}'
export VDDK_SECRET=$(oc get provider vcenter-vddk -n openshift-mtv -o jsonpath='{.spec.secret.name}')
scripts/vddk-state.sh | diff $WORK/vddk-before.txt - || true
```

```text
NAME     TYPE     FROM         STATUS     STARTED         DURATION
vddk-4   Docker   Dockerfile   Complete   59 seconds ago   16s
NAME   IMAGE REPOSITORY                                                      TAGS     UPDATED
vddk   image-registry.openshift-image-registry.svc:5000/openshift-mtv/vddk   latest   46 seconds ago
image-registry.openshift-image-registry.svc:5000/openshift-mtv/vddk@sha256:7546fc1a8097036f3b02c54eb33fc12a2cc2ba4fdfcf3e8a35f1ddbb749c0969
1c1
< build-counter: 3
---
> build-counter: 4
4,5c4,5
< is-status-tags: 
< builds: 
---
> is-status-tags: [{"items":[{"created":"2026-11-13T08:44:14Z", ... "tag":"latest"}]
> builds: build.build.openshift.io/vddk-4 
```

Look at the output. The build phase is `Complete`, the image stream `vddk` has the tag `latest`, and the provider's `vddkInitImage` names that image in `openshift-mtv`. The `diff` lists exactly what this step added: one build, one tag and a higher build counter. If the build phase is `Failed`, read its log with `oc logs` on the build name.

Pods in the target namespace pull that image from `openshift-mtv`, and Red Hat's guide says a provider outside that namespace gets an image pull error until pull access is granted. Create the target namespace and grant the access:

```sh
oc apply -f manifests/00-namespace.yaml
oc apply -f manifests/02-pull-access.yaml
oc wait provider/vcenter-vddk -n openshift-mtv --for=condition=Ready --timeout=10m
oc get provider vcenter-vddk -n openshift-mtv
```

```text
namespace/mtv-vddk-demo created
rolebinding.rbac.authorization.k8s.io/mtv-vddk-demo-image-puller created
provider.forklift.konveyor.io/vcenter-vddk condition met
NAME           TYPE      STATUS   READY   CONNECTED   INVENTORY   URL                                            AGE
vcenter-vddk   vsphere   Ready    True    True        True        https://vcenter.example.com/sdk   23s
```

Look at the output. The provider `vcenter-vddk` is `Ready`, `Connected` and has an inventory.

<!-- ev: upload-build -->

### If the provider stays Staging

The console's second reconcile can leave the inventory collector in a retry loop with the error "disk I/O error (522)", and the provider stays in `Staging` with an empty `READY` column. Delete the `forklift-controller` pod. The deployment starts a new one. Then read the provider again until it is `Ready`:

```sh
oc delete pod -n openshift-mtv $(oc get pod -n openshift-mtv -o name | grep forklift-controller | cut -d/ -f2)
oc get provider vcenter-vddk -n openshift-mtv
```

```text
pod "forklift-controller-7d97c9df5d-rrtvx" deleted from openshift-mtv namespace
NAME           TYPE      STATUS   READY   CONNECTED   INVENTORY   URL                                            AGE
vcenter-vddk   vsphere   Ready    True    True        True        https://vcenter.example.com/sdk   9m53s
```

The provider was `Ready` about two and a half minutes after the pod was deleted.

<!-- ev: defect-staging -->

## Step 4: Migrate cold with VDDK

Create the maps and a `cold` plan for `vddk-up-cold`, run the migration, time it and compare the checksum. MTV validates the VDDK image with the job `vddk-validator` in `mtv-vddk-demo`. If the plan does not become `Ready` and shows `VDDKInvalid`, read that job's init container log: `oc logs -n mtv-vddk-demo job/vddk-validator -c vddk-side-car`. Each map, plan and migration manifest in this page is a template: `envsubst` fills in the provider, the plan name, the type and the VM.

```sh
export PROVIDER=vcenter-vddk PLAN=vddk-up-cold TYPE=cold VM_NAME=vddk-up-cold
envsubst '$PROVIDER' < manifests/04-maps.yaml | oc apply -f -
envsubst '$PROVIDER $PLAN $TYPE $VM_NAME' < manifests/05-plan.yaml | oc apply -f -
oc wait plan/$PLAN -n openshift-mtv --for=condition=Ready --timeout=15m
envsubst '$PLAN' < manifests/06-migration.yaml | oc apply -f -
oc wait migration/$PLAN -n openshift-mtv --for=condition=Succeeded --timeout=60m
scripts/duration.sh $PLAN
scripts/check-payload.sh $VM_NAME
echo "$EXPECTED"
```

```text
migration.forklift.konveyor.io/vddk-up-cold condition met
142 seconds
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324  /var/tmp/payload.bin
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324
```

Look at the output. The migration reports `Succeeded`. The line `duration.sh` prints is the VDDK baseline. The checksum from the migrated guest and the expected checksum are the same.

<!-- ev: vddk-cold-time -->
<!-- ev: vddk-upload-cold -->
<!-- ev: checksums -->

## Step 5: Migrate cold without VDDK, with certificate checks on

Create a second provider with no `vddkInitImage`. Without VDDK, MTV reads the disk files over HTTPS from the vCenter datastore browser and converts the guest in a pod. Red Hat states that VDDK is optional for cold migration and required for warm migration, and that running without it is not recommended and can be much slower. See the [MTV 5.0 planning guide](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index).

The provider secret holds the vCenter certificate, as for the VDDK provider. Run the migration and read the result.

```sh
govc about.cert -show > $WORK/vcenter.pem
oc create secret generic vcenter-novddk -n openshift-mtv --from-literal=user="$GOVC_USERNAME" --from-literal=password="$GOVC_PASSWORD" --from-file=cacert=$WORK/vcenter.pem
envsubst '$VCENTER_HOST' < manifests/03-provider-novddk.yaml | oc apply -f -
oc wait provider/vcenter-novddk -n openshift-mtv --for=condition=Ready --timeout=5m
export PROVIDER=vcenter-novddk PLAN=novddk-cold TYPE=cold VM_NAME=novddk-cold
envsubst '$PROVIDER' < manifests/04-maps.yaml | oc apply -f -
envsubst '$PROVIDER $PLAN $TYPE $VM_NAME' < manifests/05-plan.yaml | oc apply -f -
oc wait plan/$PLAN -n openshift-mtv --for=condition=Ready --timeout=15m
envsubst '$PLAN' < manifests/06-migration.yaml | oc apply -f -
oc wait migration/$PLAN -n openshift-mtv --for=condition=Failed --timeout=30m
oc get migration/$PLAN -n openshift-mtv -o jsonpath='{.status.vms[0].error}{"\n"}'
```

```text
provider.forklift.konveyor.io/vcenter-novddk condition met
migration.forklift.konveyor.io/novddk-cold condition met
{"phase":"ConvertGuest","reasons":["Guest conversion failed. See pod logs for details."]}
```

Read the log of the convert pod, which runs in `mtv-vddk-demo`:

```sh
oc logs -n mtv-vddk-demo $(oc get pod -n mtv-vddk-demo -o name | grep novddk-cold-vm | head -1) | grep 'error 60'
```

```text
virt-v2v: error: downloading https://vcenter.example.com/folder/novddk-cold/novddk-cold%5f64-flat.vmdk?dcPath=IBMCloud&dsName=workload%255fshare%255fv0gzt: external command ‘'curl' -q --config '/tmp/guestfscurl67fcd5.conf'’: exited with error 60
```

Look at the output. The provider is `Ready` and the migration is `Failed` with "Guest conversion failed". The log of the convert pod shows curl error 60, a certificate verification failure: the HTTPS disk download does not use the `cacert` in the provider secret.

<!-- ev: novddk-curl60 -->

## Step 6: Migrate cold without VDDK, with certificate checks off

Turn certificate verification off for this provider by adding `insecureSkipVerify` to its secret. This switches off the check for every connection the provider makes, so use it only on a lab provider such as this one. Delete the failed `novddk-cold` migration and plan, which already removed their PVCs, and create them again under the same names. Then create a `warm` plan on the same provider to see how plan validation treats warm migration without VDDK.

```sh
oc patch secret vcenter-novddk -n openshift-mtv --type merge -p '{"stringData":{"insecureSkipVerify":"true"}}'
oc delete migration/$PLAN plan/$PLAN -n openshift-mtv
oc wait provider/vcenter-novddk -n openshift-mtv --for=condition=Ready --timeout=5m
envsubst '$PROVIDER $PLAN $TYPE $VM_NAME' < manifests/05-plan.yaml | oc apply -f -
oc wait plan/$PLAN -n openshift-mtv --for=condition=Ready --timeout=15m
envsubst '$PLAN' < manifests/06-migration.yaml | oc apply -f -
oc wait migration/$PLAN -n openshift-mtv --for=condition=Succeeded --timeout=90m
scripts/duration.sh $PLAN
scripts/check-payload.sh $VM_NAME
echo "$EXPECTED"
PLAN=novddk-warm TYPE=warm envsubst '$PROVIDER $PLAN $TYPE $VM_NAME' < manifests/05-plan.yaml | oc apply -f -
sleep 30
oc get plan/novddk-warm -n openshift-mtv -o jsonpath='{range .status.conditions[*]}{.type}{"\t"}{.status}{"\t"}{.message}{"\n"}{end}'
```

```text
secret/vcenter-novddk patched
migration.forklift.konveyor.io "novddk-cold" deleted from openshift-mtv namespace
plan.forklift.konveyor.io "novddk-cold" deleted from openshift-mtv namespace
provider.forklift.konveyor.io/vcenter-novddk condition met
plan.forklift.konveyor.io/novddk-cold condition met
migration.forklift.konveyor.io/novddk-cold condition met
1523 seconds
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324  /var/tmp/payload.bin
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324
plan.forklift.konveyor.io/novddk-warm created
NetMapPreservingIPsOnPodNetwork	True	Your migration plan preserves the static IPs of VMs and uses Pod Networking target network mapping. ...
VMAlreadyExists	True	Target VM already exists.
VMMissingGuestIPs	True	Guest information on vNICs is missing, cannot preserve static IPs. ...
VMMissingChangedBlockTracking	True	Changed Block Tracking (CBT) has not been enabled on some VM. ...
MacConflicts	True	VM  id:vm-4659 name:'novddk-cold'  has MAC address conflicts: ...
VDDKInitImageUnavailable	True	VDDK image is required for warm migration. Set it on the source provider or configure a global VDDK image.
```

Look at the output. The migration reports `Succeeded` and the checksums are the same. Compare the duration with the VDDK duration from step 4: that difference is the cost of reading the disk over HTTPS instead of through VDDK. The warm plan shows six conditions: `NetMapPreservingIPsOnPodNetwork`, `VMAlreadyExists`, `VMMissingGuestIPs`, `VMMissingChangedBlockTracking`, `MacConflicts` and `VDDKInitImageUnavailable`. The other five report the pod network map, the VM that already exists, missing guest IPs, missing changed block tracking and a MAC address conflict. `VDDKInitImageUnavailable` is the one that matters here: plan validation reports that warm migration needs a VDDK image.

<!-- ev: novddk-cold -->
<!-- ev: novddk-cold-time -->
<!-- ev: warm-needs-vddk -->

## Unsupported: the copy appliance

**The copy appliance is not in Red Hat's MTV 5.0 documentation, the upstream project builds it as a developer preview, and this section is not for production use.** It is an alternative to VDDK: MTV clones a helper VM in vCenter, attaches the source VM's disks to it, and migration pods read the disks from that VM over the network. The settings in this section come from the upstream Forklift source and from `oc explain` on the cluster, not from vendor documentation. The section runs last because enabling it restarts MTV pods. Use a throwaway clone only: the source disk is attached to a second VM while the appliance runs.

### Appliance step 1: Check that the cluster reaches the appliance network

The appliance VM sits on a vCenter network that you choose, and migration pods connect to it on port 22 (setup), 8443 and 10809 upward (disk exports). Create a probe VM on that network and test those ports from a pod. `REFUSED` means the VM answered and nothing listens on the port, which proves the route works. `TIMEOUT` means the route or a firewall blocks it.

```sh
scripts/create-vm.sh appl-probe on
export PROBE_IP=$(govc vm.ip -wait 10m /IBMCloud/vm/mtv-vddk-tutorial/appl-probe)
echo "$PROBE_IP"
envsubst '$PROBE_IP' < manifests/07-appliance-probe.yaml | oc apply -f -
oc wait pod/probe -n mtv-vddk-probe --for=jsonpath='{.status.phase}'=Succeeded --timeout=3m
oc logs probe -n mtv-vddk-probe
oc delete namespace mtv-vddk-probe --wait=true
```

```text
172.16.100.60
OPEN    172.16.100.60:22
REFUSED 172.16.100.60:8443
REFUSED 172.16.100.60:10809
REFUSED 172.16.100.60:10810
```

Look at the output. Port 22 is `OPEN`, and ports 8443, 10809 and 10810 are `REFUSED`. A `TIMEOUT` on any of them ends this section: the cluster cannot reach the appliance network, and you continue at "Appliance step 5" to clean up.

### Appliance step 2: Remove the VDDK-free provider and turn the feature on

While the feature is on, MTV uses the copy appliance for every vSphere plan whose provider has no VDDK image, so delete the VDDK-free provider first. Then record the current value, set `feature_copy_appliance` to `"true"` on the `ForkliftController` and wait for the restarted pods. The operator restarts the controller and inventory pods and creates the image stream `copy-appliance-nbd`.

```sh
oc delete migration/novddk-cold plan/novddk-cold plan/novddk-warm networkmap/vcenter-novddk-net storagemap/vcenter-novddk-storage provider/vcenter-novddk secret/vcenter-novddk -n openshift-mtv --ignore-not-found
oc delete vm/novddk-cold -n mtv-vddk-demo --ignore-not-found
oc get forkliftcontroller forklift-controller -n openshift-mtv -o jsonpath='{.spec.feature_copy_appliance}{"\n"}'
oc patch forkliftcontroller forklift-controller -n openshift-mtv --type merge -p '{"spec":{"feature_copy_appliance":"true"}}'
sleep 30
oc get deploy -n openshift-mtv
oc wait deploy --all -n openshift-mtv --for=condition=Available --timeout=10m
oc get is copy-appliance-nbd -n openshift-mtv
```

```text
false
forkliftcontroller.forklift.konveyor.io/forklift-controller patched
forklift-controller                    1/1     1            1           38h
deployment.apps/forklift-controller condition met
NAME                 IMAGE REPOSITORY                                                                    TAGS     UPDATED
copy-appliance-nbd   image-registry.openshift-image-registry.svc:5000/openshift-mtv/copy-appliance-nbd   latest   27 seconds ago
```

Look at the output. The first line is `false`, the value to restore later. Every deployment is `Available`, and the image stream `copy-appliance-nbd` exists.

### Appliance step 3: Create the provider and the appliance template

The appliance needs a resource pool, a datastore, a folder and a network in vCenter. Create the provider with those settings, then the `CopyApplianceTemplate`. A pod on the cluster builds an OVF from the base image and imports it into vCenter as the template `appl-template`. The template's name must be the provider name followed by `-copy-appliance-template`, and so must `spec.templateName`: the controller looks for a VM named after the `CopyApplianceTemplate` resource.

```sh
export APPLIANCE_POOL=$(govc find /IBMCloud/host -type p | head -1)
echo "$APPLIANCE_POOL"
oc create secret generic vcenter-appliance -n openshift-mtv --from-literal=user="$GOVC_USERNAME" --from-literal=password="$GOVC_PASSWORD" --from-file=cacert=$WORK/vcenter.pem
envsubst '$VCENTER_HOST $APPLIANCE_POOL' < manifests/09-provider-appliance.yaml | oc apply -f -
oc wait provider/vcenter-appliance -n openshift-mtv --for=condition=Ready --timeout=5m
oc apply -f manifests/08-appliance-template.yaml
until oc get copyappliancetemplate vcenter-appliance-copy-appliance-template -n openshift-mtv -o jsonpath='{.status}' | grep -qiE 'ready|succeeded|failed|error'; do sleep 15; done
oc get copyappliancetemplate vcenter-appliance-copy-appliance-template -n openshift-mtv -o yaml
govc vm.info vcenter-appliance-copy-appliance-template
```

```text
/IBMCloud/host/vcs-nfs-mgmt/Resources
secret/vcenter-appliance created
provider.forklift.konveyor.io/vcenter-appliance created
provider.forklift.konveyor.io/vcenter-appliance condition met
copyappliancetemplate.forklift.konveyor.io/vcenter-appliance-copy-appliance-template created
...
status:
  completionTime: "2026-11-13T09:23:36Z"
  conditions:
  - category: Required
    message: Copy appliance template is ready.
    status: "True"
    type: Ready
  phase: Succeeded
  stage: Finished
  template:
    importedAt: "2026-11-13T09:23:36Z"
    moref: vm-4662
Name:           vcenter-appliance-copy-appliance-template
  Path:         /IBMCloud/vm/mtv-vddk-tutorial/vcenter-appliance-copy-appliance-template
  Memory:       4096MB
  CPU:          2 vCPU(s)
  Power state:  poweredOff
```

Look at the output. The template's phase is `Succeeded` after about 3.5 minutes, and `govc vm.info` lists the template `vcenter-appliance-copy-appliance-template` in the folder `mtv-vddk-tutorial`. If the status reports an error, read it: it names the step that failed, such as the image pull or the OVF import. The template's name must match its resource name because the controller ignores `spec.templateName`, a product defect.

<!-- ev: defect-templatename -->

### Appliance step 4: Migrate a throwaway clone through the appliance

Create the maps and a `cold` plan for `appl-cold` on the appliance provider and run the migration. The provider has no VDDK image, so MTV uses the appliance. While it runs, list the VMs in the folder to see the appliance.

```sh
export PROVIDER=vcenter-appliance PLAN=appl-cold TYPE=cold VM_NAME=appl-cold
envsubst '$PROVIDER' < manifests/04-maps.yaml | oc apply -f -
envsubst '$PROVIDER $PLAN $TYPE $VM_NAME' < manifests/05-plan.yaml | oc apply -f -
oc wait plan/$PLAN -n openshift-mtv --for=condition=Ready --timeout=15m
envsubst '$PLAN' < manifests/06-migration.yaml | oc apply -f -
sleep 120
govc ls /IBMCloud/vm/mtv-vddk-tutorial
oc get copyappliance -n openshift-mtv
oc wait migration/$PLAN -n openshift-mtv --for=condition=Succeeded --timeout=90m
scripts/duration.sh $PLAN
scripts/check-payload.sh $VM_NAME
echo "$EXPECTED"
```

```text
/IBMCloud/vm/mtv-vddk-tutorial/forklift-copy-vm-4651-qrckh
NAME                          READY   PHASE             AGE
forklift-copy-vm-4651-qrckh   True    DeployCompleted   112s
migration.forklift.konveyor.io/appl-cold condition met
311 seconds
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324  /var/tmp/payload.bin
084a34061edf2b0ebfcd2344d2eee0e54d99aa0dfb987fdfa6aa730b7c9b0324
```

Look at the output. The folder listing shows an appliance VM named `forklift-copy-vm-` followed by a number and a suffix, besides the source VMs and the template. The migration removes its own appliance VM when it ends. The migration reports `Succeeded` and the checksums are the same.

<!-- ev: copy-appliance-cold -->
<!-- ev: copy-appliance-time -->

### Appliance step 5: Clean up the copy appliance

Delete the plan, maps, provider and template, then the probe VM. The migration removes its own appliance VM, and the teardown script is a safety check: it detaches the source disks from any leftover appliance VM before destroying it, because destroying a VM deletes the disks attached to it. Turn the feature back off with the value you recorded, delete the image stream the feature created, and check that every pod is running again.

```sh
oc delete migration/appl-cold plan/appl-cold networkmap/vcenter-appliance-net storagemap/vcenter-appliance-storage copyappliancetemplate/vcenter-appliance-copy-appliance-template provider/vcenter-appliance secret/vcenter-appliance -n openshift-mtv --ignore-not-found
oc get copyappliance -n openshift-mtv
scripts/appliance-teardown.sh
govc vm.destroy /IBMCloud/vm/mtv-vddk-tutorial/appl-probe
oc patch forkliftcontroller forklift-controller -n openshift-mtv --type merge -p '{"spec":{"feature_copy_appliance":"false"}}'
sleep 30
oc delete is copy-appliance-nbd -n openshift-mtv --ignore-not-found
oc wait deploy --all -n openshift-mtv --for=condition=Available --timeout=10m
oc get pods -n openshift-mtv
govc ls /IBMCloud/vm/mtv-vddk-tutorial
```

```text
No resources found in openshift-mtv namespace.
forkliftcontroller.forklift.konveyor.io/forklift-controller patched
imagestream.image.openshift.io "copy-appliance-nbd" deleted from openshift-mtv namespace
deployment.apps/forklift-controller condition met
NAME                                                    READY   STATUS      RESTARTS      AGE
forklift-controller-7d97c9df5d-wv25m                    2/2     Running     0             27s
/IBMCloud/vm/mtv-vddk-tutorial/appl-cold
/IBMCloud/vm/mtv-vddk-tutorial/novddk-cold
/IBMCloud/vm/mtv-vddk-tutorial/vddk-up-cold
```

Look at the output. The `copyappliance` list is empty. Every pod in `openshift-mtv` is `Running` or `Completed`, and the folder holds only `vddk-up-cold`, `novddk-cold` and `appl-cold`. If a command names a VM that does not exist, run the next one: each `govc vm.destroy` takes one name. The three VMs keep their own disks, because the teardown detached before it destroyed.

## Clean-up

Delete the remaining plans, maps, provider and secrets in `openshift-mtv`, the conversion records MTV leaves there, the pull-access binding and the target namespace. Remove the builds and image tag that the console upload created, and leave the build config and image stream, which the operator owns. Then delete the VMs, disk images and folder in vCenter, and compare the MTV-owned objects with the state recorded in step 1.

```sh
oc delete migration/vddk-up-cold plan/vddk-up-cold networkmap/vcenter-vddk-net storagemap/vcenter-vddk-storage -n openshift-mtv --ignore-not-found
oc delete provider/vcenter-vddk secret/$VDDK_SECRET -n openshift-mtv --ignore-not-found
oc delete migration/novddk-cold plan/novddk-cold plan/novddk-warm networkmap/vcenter-novddk-net storagemap/vcenter-novddk-storage provider/vcenter-novddk secret/vcenter-novddk -n openshift-mtv --ignore-not-found
for o in $(oc get conversion,pod,secret -n openshift-mtv -o name | grep -E '/(vddk-up|novddk|appl)-'); do oc delete $o -n openshift-mtv; done
oc delete -f manifests/02-pull-access.yaml --ignore-not-found
oc delete namespace mtv-vddk-demo --wait=true
oc delete build -n openshift-mtv -l openshift.io/build-config.name=vddk
oc tag -d vddk:latest -n openshift-mtv
govc vm.destroy /IBMCloud/vm/mtv-vddk-tutorial/vddk-up-cold
govc vm.destroy /IBMCloud/vm/mtv-vddk-tutorial/novddk-cold
govc vm.destroy /IBMCloud/vm/mtv-vddk-tutorial/appl-cold
for k in vddk-up-cold novddk-cold appl-cold appl-probe; do govc datastore.rm -ds workload_share_v0gzt mtv-vddk-tutorial/cidata-$k.iso; done
govc datastore.rm -ds workload_share_v0gzt mtv-vddk-tutorial
govc object.destroy /IBMCloud/vm/mtv-vddk-tutorial
scripts/vddk-state.sh | diff $WORK/vddk-before.txt -
oc get provider,plan,networkmap,storagemap,migration -n openshift-mtv
oc get conversion -n openshift-mtv -o name | grep -E '/(vddk-up|novddk|appl)-' | wc -l
oc get pv | grep -c mtv-vddk-demo
for n in 'vddk-up-*' 'novddk-*' 'appl-*' 'forklift-copy*'; do govc find /IBMCloud/vm -name "$n" | wc -l; done
govc datastore.ls -ds workload_share_v0gzt | grep -ci mtv-vddk
rm -r "$WORK"
unset WORK GOVC_USERNAME GOVC_PASSWORD PAYLOAD_TOKEN EXPECTED SSH_PUB_KEY ESXI_HOSTS VCENTER_HOST VDDK_SECRET PROVIDER PLAN TYPE VM_NAME PROBE_IP APPLIANCE_POOL
```

```text
1c1
< build-counter: 3
---
> build-counter: 4
3c3
< is-spec-tags: [{"annotations":null,"generation":6,"importPolicy":{"importMode":"Legacy"},"name":"latest","referencePolicy":{"type":"Source"}}]
---
> is-spec-tags: 
NAME                                 TYPE        STATUS   READY   CONNECTED   INVENTORY   URL   AGE
provider.forklift.konveyor.io/host   openshift   Ready    True    True        True              39h
0
0
0
0
0
0
0
```

Look at the output. The `diff` ends with the build counter and the image stream generation higher than the start state, and the counter cannot be reset. The operator re-creates its own `latest` spec tag about a minute after `oc tag -d`, which raises the generation again and the counter by no more than one more build. This is expected: the run behind this page showed the build counter at 4 (start 3) and the generation at 8 (start 6) a minute after the clean-up. The `diff` in the output ran before the operator restored the tag, so it also lists the empty `is-spec-tags` line. Everything else matches the state from step 1. Only the provider `host` remains in `openshift-mtv`, and every count is `0`.

<!-- ev: objects-restored -->

## Measured times

Table 1. Duration of one cold migration of a 5 GiB disk on a single-node cluster

| Path | Duration |
|---|---|
| Cold with VDDK | 142 seconds |
| Cold without VDDK, certificate check off | 1523 seconds |
| Cold with the copy appliance | 311 seconds |

All three migrations produced the checksum written before the move. A second run of the same steps gave 155, 1535 and 302 seconds, a spread of 13, 12 and 9 seconds between the two runs.

<!-- ev: timings -->

## Next steps

- Read the [MTV vSphere tutorial](../mtv-vsphere/README.md) for warm migration with VDDK.
- Read the [MTV 5.0 planning guide](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index) for the VDDK options in the provider wizard.

## Where these come from

- [MTV 5.0 planning guide (Red Hat)](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index)
