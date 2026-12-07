# Migrate a Hyper-V VM to OpenShift Virtualization with MTV

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Use the Migration Toolkit for Virtualization 5.0 Hyper-V provider to cold-migrate a VM from Hyper-V to OpenShift and confirm its data with a checksum.

Time: 1 hour

This is part 2 of 2. Part 1, [Build a Hyper-V host on IBM Cloud VPC as a migration source](host.md), creates the host and the VM `ubuntu-src` that this page migrates.

By the end of this tutorial you will have:

- an account of how the Hyper-V provider reads inventory and disks, and which ports it needs
- the SMB CSI driver that the provider needs
- a provider secret created without printing the password
- a network map, a storage map and a plan for a Hyper-V VM
- a migrated VM whose checksum matches the source VM
- a clean-up that removes every object the page created

![Top to bottom: the Hyper-V host with the VM ubuntu-src and its SMB share; the namespace openshift-mtv with the SMB CSI driver, the provider hyperv-source and the maps, plan and migration; and the namespace hyperv-demo with a 30 GiB PVC on lvms-vg1 and the migrated VM. The provider reads inventory over WinRM on port 5986 and the CSI driver mounts the share over SMB on port 445; the plan converts the disk onto the PVC and the VM boots from it.](images/mtv-hyperv.drawio.svg)

[Download the diagram](images/mtv-hyperv.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels were already there.

1. The SMB CSI driver `smb.csi.k8s.io` on the cluster (step 1).
2. The provider `hyperv-source` and the `HyperVProviderServer` that the controller creates for it (steps 2 and 3).
3. The maps `hyperv-netmap` and `hyperv-storagemap`, the plan `hyperv-plan` and the migration `hyperv-migration` (steps 4 to 6).
4. The PVC on `lvms-vg1` and the migrated VM `ubuntu-src` in `hyperv-demo` (steps 6 and 7).

## Terms used in this page

- **Hyper-V provider**: the MTV source type `hyperv`. It reads inventory over WinRM and the VM disks over SMB.
- **HyperVProviderServer**: the resource the controller creates for each Hyper-V provider. It runs a pod that mounts the SMB share.
- **SMB CSI driver**: the storage driver `smb.csi.k8s.io` that mounts the host's share into that pod.
- **Cold migration**: migration of a VM that is shut down for the copy. It is the only type the Hyper-V provider supports.
- **NetworkMap and StorageMap**: the resources that say which target network and storage class replace each source network and storage.
- **Plan and Migration**: the plan names the VMs and maps. The migration starts one run of the plan.

## Before you begin

You need:

- Part 1 finished up to step 6, with the VM `ubuntu-src` running on the host `hyperv-mtv-host`, `HYPERV_IP` and `STATE_DIR` still set, and the checksum of `payload.bin` noted.
- `oc` logged in to your cluster as a cluster administrator with a token-based user, so that `oc whoami -t` returns a token. Run `oc login` with the cluster administrator credentials. A kubeconfig that authenticates with a client certificate has no token, and step 3 fails with it. Never print the token.
- `virtctl` 1.9 or later, `jq` and `envsubst` on your workstation.
- About 30 GiB free in the `lvms-vg1` thin pool.

The provider has two paths to the host. It runs PowerShell over WinRM on port 5986 with TLS to list VMs, disks and networks. It reads the disks over SMB on port 445 from one share. The migration is a cold migration: virt-v2v converts each disk file from the share and writes it to a PVC. A running VM is stopped for the copy. The provider is a Technology Preview in MTV 2.12.

<!-- ev: provider-design -->
<!-- ev: tech-preview -->

Run the commands from `tutorials/mtv-hyperv`. Download the files for this tutorial from this page: [openshift-v5-mtv-hyperv.tar.gz](../../openshift-v5-mtv-hyperv.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Install the SMB CSI driver

The provider cannot become ready without the driver `smb.csi.k8s.io`. The cluster has only the LVM Storage and IBM file drivers. Install the CIFS/SMB CSI Driver Operator from the `redhat-operators` catalog, create the driver resource, and wait until the driver is registered.

```sh
oc apply -f migrate/01-smb-csi.yaml
for i in $(seq 1 60); do oc get csidriver smb.csi.k8s.io >/dev/null 2>&1 && break; sleep 10; done
oc get csv -n openshift-cluster-csi-drivers
oc get csidriver smb.csi.k8s.io
```

```text
operatorgroup.operators.coreos.com/smb-csi-driver-operator created
subscription.operators.coreos.com/smb-csi-driver-operator created
clustercsidriver.operator.openshift.io/smb.csi.k8s.io created
NAME                                          DISPLAY                          VERSION              RELEASE   REPLACES                                PHASE
cluster-observability-operator.v1.5.5         Cluster Observability Operator   1.5.5                          cluster-observability-operator.v1.5.4   Succeeded
smb-csi-driver-operator.v5.0.0-202611030132   CIFS/SMB CSI Driver Operator     5.0.0-202611030132                                                     Succeeded
NAME             ATTACHREQUIRED   PODINFOONMOUNT   STORAGECAPACITY   TOKENREQUESTS   REQUIRESREPUBLISH   MODES                  AGE
smb.csi.k8s.io   false            true             false             <unset>         false               Persistent,Ephemeral   7s
```

Look at the output. The operator CSV is `Succeeded` and the driver `smb.csi.k8s.io` is listed. The driver took about 5 minutes to appear after the apply, and the 10-minute loop covers that wait.

## Step 2: Create the secret and the provider

Create the secret from the password file that part 1 wrote, so that the password is never on a command line. The secret holds the host account, the SMB share and the instruction to skip certificate verification, because the host has a self-signed certificate. Then create the provider and wait for it to be ready.

```sh
oc create secret generic hyperv-secret -n openshift-mtv \
  --from-literal=username=Administrator \
  --from-literal=smbUrl="//${HYPERV_IP}/VMShare" \
  --from-literal=insecureSkipVerify=true \
  --from-file=password="$STATE_DIR/admin.pass"
envsubst < migrate/02-provider.yaml | oc apply -f -
oc wait provider/hyperv-source -n openshift-mtv --for=condition=Ready --timeout=5m
oc get provider -n openshift-mtv
oc get hypervproviderserver -n openshift-mtv
```

```text
secret/hyperv-secret created
provider.forklift.konveyor.io/hyperv-source created
provider.forklift.konveyor.io/hyperv-source condition met
NAME            TYPE        STATUS   READY   CONNECTED   INVENTORY   URL           AGE
host            openshift   Ready    True    True        True                      32h
hyperv-source   hyperv      Ready    True    True        True        10.243.20.4   34s
NAME                  PHASE   SERVICE
hyperv-source-ntvrx   Ready   hyperv-source-8kjss
```

Look at the output. The provider `hyperv-source` has the type `hyperv` and is `Ready`. One `HyperVProviderServer` exists for it.

## Step 3: Read the inventory

The controller's inventory service holds what the provider found. Ask it for the VM and the network, and keep their IDs for the maps and the plan.

```sh
PROVIDER_UID=$(oc get provider hyperv-source -n openshift-mtv -o jsonpath='{.metadata.uid}')
TOKEN=$(oc whoami -t)
CTRL_POD=$(oc get pods -n openshift-mtv -l control-plane=controller-manager -o jsonpath='{.items[0].metadata.name}')
inv() { oc exec "$CTRL_POD" -n openshift-mtv -c inventory -- curl -sk -H "Authorization: Bearer $TOKEN" "https://localhost:8443/providers/hyperv/${PROVIDER_UID}/$1"; }
export VM_ID=$(inv vms | jq -r '.[] | select(.name=="ubuntu-src") | .id')
export NETWORK_ID=$(inv networks | jq -r '.[] | select(.name=="NatSwitch") | .id')
inv "vms/$VM_ID" | jq '{name, powerState, firmware}'
echo "$VM_ID $NETWORK_ID"
```

```text
{
  "name": "ubuntu-src",
  "powerState": "On",
  "firmware": "uefi"
}
70e98aff-0a24-4fb1-90a5-feb392c3f015 9b893580-7c78-4940-ad5a-531c6db790dd
```

Look at the output. The VM `ubuntu-src` is listed with its power state and firmware, and both IDs are set.

## Step 4: Create the maps

Map the Hyper-V switch `NatSwitch` to the pod network, and the single Hyper-V storage `storage-0` to the storage class `lvms-vg1`. Hyper-V always reports one storage, with the ID `storage-0`.

```sh
envsubst < migrate/03-maps.yaml | oc apply -f -
oc get networkmap,storagemap -n openshift-mtv
```

```text
networkmap.forklift.konveyor.io/hyperv-netmap created
storagemap.forklift.konveyor.io/hyperv-storagemap created
NAME                                            READY   AGE
networkmap.forklift.konveyor.io/hyperv-netmap   True    1s
NAME                                                READY   AGE
storagemap.forklift.konveyor.io/hyperv-storagemap   True    1s
```

Look at the output. Both maps are listed with the status `Ready`.

## Step 5: Create the plan

Create the target namespace `hyperv-demo` and a plan of type `cold` for the VM. Wait for the plan to be ready and read its conditions.

```sh
envsubst < migrate/04-plan.yaml | oc apply -f -
oc wait plan/hyperv-plan -n openshift-mtv --for=condition=Ready --timeout=5m
oc get plan hyperv-plan -n openshift-mtv -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
```

```text
namespace/hyperv-demo created
plan.forklift.konveyor.io/hyperv-plan created
plan.forklift.konveyor.io/hyperv-plan condition met
NetMapPreservingIPsOnPodNetwork=True Your migration plan preserves the static IPs of VMs and uses Pod Networking target network mapping. This combination isn't supported, because VM IPs aren't preserved in Pod Networking migrations.
VMMissingGuestIPs=True Guest information on vNICs is missing, cannot preserve static IPs. Make sure Hyper-V Integration Services is installed and the VM is running.
Ready=True The migration plan is ready.
```

Look at the output. The plan has the condition `Ready=True` and no `Critical` condition. Two non-critical warning conditions are expected. `NetMapPreservingIPsOnPodNetwork` reports that static IPs are not preserved with the pod network. `VMMissingGuestIPs` can stay `True` even when Key-Value Pair Exchange reports `OK`, because the inventory reads the guest addresses later. It does not block the migration.

## Step 6: Run the migration

Start the migration and wait for it to finish. The provider-server pod reads the VHDX file over SMB, virt-v2v converts it, and the result lands in a PVC in `hyperv-demo`. A 30 GiB dynamic disk with a few gigabytes of data takes several minutes.

```sh
oc apply -f migrate/05-migration.yaml
oc wait migration/hyperv-migration -n openshift-mtv --for=condition=Succeeded --timeout=60m
oc get plan hyperv-plan -n openshift-mtv -o jsonpath='{range .status.migration.vms[*]}{.name}{" "}{.phase}{" "}{.completed}{"\n"}{end}'
oc get vm,pvc -n hyperv-demo
```

```text
migration.forklift.konveyor.io/hyperv-migration created
migration.forklift.konveyor.io/hyperv-migration condition met
ubuntu-src Completed 2026-11-13T02:17:36Z
NAME                                    AGE   STATUS     READY
virtualmachine.kubevirt.io/ubuntu-src   1s    Starting   False
NAME                                                               STATUS   VOLUME                                            CAPACITY   ACCESS MODES   STORAGECLASS
persistentvolumeclaim/hyperv-plan-ubuntu-src-disk-0-5wr88          Bound    pvc-ff2e3885-9343-48e9-acaf-7db1e93af120          30Gi       RWO            lvms-vg1
persistentvolumeclaim/hyperv-pvc-hyperv-source-hyperv-plan-kv84j   Bound    hyperv-store-pv-hyperv-source-hyperv-plan-bchpq   1Gi        ROX
```

Look at the output. The plan lists `ubuntu-src` as complete. The namespace `hyperv-demo` holds the VM `ubuntu-src`, a 30 GiB PVC on `lvms-vg1` and a 1 GiB PVC for the SMB share that the transfer uses.

## Step 7: Wait for the VM and compare the checksum

The plan starts the VM, because the source VM was running, so there is no start command. Wait until the VMI is ready and SSH answers. Log in with the guest key from part 1 and compare the checksum of `payload.bin` with the one you noted.

```sh
oc wait vmi/ubuntu-src -n hyperv-demo --for=condition=Ready --timeout=15m
vmssh() { virtctl ssh -n hyperv-demo -i "$STATE_DIR/guest" -l demo -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$1" vm/ubuntu-src; }
for i in $(seq 1 18); do vmssh true >/dev/null 2>&1 && break; sleep 10; done
vmssh 'cat data/note.txt; sha256sum data/payload.bin; cat data/payload.sha256'
```

```text
virtualmachineinstance.kubevirt.io/ubuntu-src condition met
written on Hyper-V before the migration
68a2bdc49244a953305e77dba1ac48714dd1c484b98cf74fbc29e23231d0671e  data/payload.bin
68a2bdc49244a953305e77dba1ac48714dd1c484b98cf74fbc29e23231d0671e  /home/demo/data/payload.bin
```

Look at the output. The note reads `written on Hyper-V before the migration`, and the two checksums match the value from part 1.

<!-- ev: migration-steps -->

## Clean-up

Delete the migration objects, the plan's Conversion records (MTV leaves them in `openshift-mtv` after the plan is deleted), the namespace with the migrated VM, the secret, the SMB driver, its CSIDriver object and its operator, and the shell functions. Delete the driver resource before its subscription and CSV, so that the operator can remove the driver. Then check that nothing is left.

```sh
oc delete -f migrate/05-migration.yaml --ignore-not-found
envsubst < migrate/04-plan.yaml | oc delete --ignore-not-found -f -
envsubst < migrate/03-maps.yaml | oc delete --ignore-not-found -f -
oc delete provider hyperv-source -n openshift-mtv
oc delete secret hyperv-secret -n openshift-mtv
oc delete clustercsidriver smb.csi.k8s.io
oc delete subscription smb-csi-driver-operator -n openshift-cluster-csi-drivers
oc delete csv -n openshift-cluster-csi-drivers -l operators.coreos.com/smb-csi-driver-operator.openshift-cluster-csi-drivers
oc delete operatorgroup smb-csi-driver-operator -n openshift-cluster-csi-drivers
oc delete csidriver smb.csi.k8s.io --ignore-not-found
oc get conversion -n openshift-mtv -o name | grep '/hyperv-plan-' | xargs -r oc delete -n openshift-mtv
unset PROVIDER_UID TOKEN CTRL_POD VM_ID NETWORK_ID
unset -f inv vmssh
oc get provider,hypervproviderserver,secret -n openshift-mtv | grep -c hyperv
oc get ns hyperv-demo 2>&1 | grep -c Active
oc get csidriver | grep -c smb
oc get pv | grep -c hyperv
```

```text
0
0
0
0
```

Look at the output. All four counts are `0`.

The host is still running and still bills. Delete it with the clean-up block at the end of [part 1](host.md#clean-up).

## Next steps

- Read the [Hyper-V provider setup guide](https://github.com/kubev2v/forklift/blob/main/docs/hyperv-setup-guide.md) in the upstream Forklift repository for static IP preservation and the network options.
- Read [Migrate a VM disk to IBM Cloud file storage](../storage-class-migration/README.md) to move the migrated disk to a different storage class.

## Where these come from

- [Hyper-V provider setup guide (upstream Forklift)](https://github.com/kubev2v/forklift/blob/main/docs/hyperv-setup-guide.md)
- [MTV 2.12 release notes, where the Hyper-V provider is a Technology Preview (Red Hat)](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/2.12/html/release_notes/index)
