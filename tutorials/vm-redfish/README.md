# Control VM power and media with KubeVirt Redfish

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Deploy KubeVirt Redfish on OpenShift Virtualization 5.0, then use `curl` to list a VM as a Redfish system, power it off and on, and insert and eject an ISO.

Time: 60 minutes

By the end of this tutorial you will have:

- the KubeVirt Redfish service deployed and exposed with a route;
- the list of cluster permissions the service needs, and what each one is for;
- a label that chooses which VMs the service exposes;
- an authenticated call with a bcrypt-hashed password that lists the VMs;
- a VM powered off and on through the Redfish API;
- an ISO inserted as virtual media and ejected;
- a cluster with the service and the demo VMs removed again.

![On your workstation, curl sends HTTPS requests with the user admin and a password to the route kubevirt-redfish in the namespace kubevirt-redfish. The route forwards plain HTTP on port 8443 to the Deployment kubevirt-redfish, which reads its chassis, user and bcrypt hash from the secret kubevirt-redfish-secret. The service powers the VM demo, which has the label redfish-enabled true, in the namespace redfish-demo, and attaches an ISO from a volume claim as a CD drive. The VM hidden has no label and is not listed.](images/vm-redfish.drawio.svg)

[Download the diagram](images/vm-redfish.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The route `kubevirt-redfish` ends TLS at the cluster router and passes plain HTTP to the service (step 4).
2. The Redfish service runs as the deployment `kubevirt-redfish`, with the cluster permissions from step 1 (steps 1 and 4).
3. The secret `kubevirt-redfish-secret` holds the chassis, the user `admin` and the bcrypt hash of the password (step 3).
4. The VM `demo` has the label `redfish-enabled: "true"`, so the service lists it, powers it off and on, and attaches virtual media to it (steps 5 to 8).
5. The persistent volume claim that holds the ISO while it is attached to `demo` (steps 7 and 8).
6. The VM `hidden` has no label, so the service does not list it (steps 2 and 5).

## Terms used in this page

- **Redfish**: an industry-standard REST API from the DMTF for managing servers. Provisioning tools use it to power servers on and off and to attach boot media ([Redfish standard](https://www.dmtf.org/standards/redfish)).
- **BMC**: baseboard management controller. A small computer on a physical server that answers Redfish calls.
- **KubeVirt Redfish**: a service that runs on the cluster and answers Redfish calls for VMs. It translates each supported call into a KubeVirt API call ([Red Hat: KubeVirt Redfish architecture](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/postinstallation-configuration#virt-kubevirt-redfish)).
- **Chassis**: a named entry in the service configuration. It pairs one namespace and one VM label selector with the users who may manage those VMs.
- **System ID**: the name of a VM in the Redfish API. With the `enhanced` convention it is `<namespace>.<vm-name>`.
- **Virtual media**: an ISO image that Redfish attaches to a VM as a CD drive. The service copies the ISO into a persistent volume claim (PVC) and attaches that claim to the VM.
- **bcrypt**: a password hashing method. The service configuration holds the bcrypt hash, not the password.

## Before you begin

You need:

- `oc` logged in to the cluster as a cluster administrator.
- OpenShift Virtualization 5.0 installed. KubeVirt Redfish is generally available in 5.0 ([Red Hat release notes, CNV-83420](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-new_virt-5-0-release-notes)).

<!-- ev: ga-status -->
- `curl`, `jq`, `openssl` and `htpasswd` on your workstation. `htpasswd` comes from the `httpd-tools` package on Linux and is installed on macOS.
- Network access to the cluster API and to the route host names under your cluster's `apps` domain.
- Outbound access from the cluster to `registry.redhat.io` for the service image, to `quay.io` for the demo VM disk, and to `dl-cdn.alpinelinux.org` for the ISO.
- A storage class that every node can reach. The template `manifests/03-redfish-config.yaml.tmpl` sets `storage_class` to `ibmc-vpc-file-vm`, the IBM Cloud VPC file storage class. Change it before step 3 if your cluster uses another class. The Red Hat procedure says not to use a node-local class such as LVM Storage for the media volume.

Run the commands from `tutorials/vm-redfish`. Download the files for this tutorial from this page: [openshift-v5-vm-redfish.tar.gz](../../openshift-v5-vm-redfish.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Create the namespace and the permissions

KubeVirt Redfish runs as a service account and uses that account's rights to start, stop and edit VMs. Create the `kubevirt-redfish` namespace, the service account, a cluster role and the binding that gives the account the role.

```sh
oc apply -f manifests/01-namespace-rbac.yaml
oc auth can-i get virtualmachines.kubevirt.io --all-namespaces --as=system:serviceaccount:kubevirt-redfish:kubevirt-redfish
oc auth can-i get virtualmachines.kubevirt.io --all-namespaces --as=system:serviceaccount:kubevirt-redfish:default
```

The output lists the four objects as `created`, then the two `can-i` answers:

```text
namespace/kubevirt-redfish created
serviceaccount/kubevirt-redfish created
clusterrole.rbac.authorization.k8s.io/kubevirt-redfish-role created
clusterrolebinding.rbac.authorization.k8s.io/kubevirt-redfish-binding created
yes
no
```

The first `can-i` line answers `yes` for the `kubevirt-redfish` account and the second answers `no` for the `default` account. The start, stop and restart actions are not checked here: the Redfish service calls them through the VM subresources in the `subresources.kubevirt.io` API group, and a direct `can-i` check on those names does not return a useful answer.

The cluster role has these rules (Red Hat lists the same rules in [Install KubeVirt Redfish](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/postinstallation-configuration#virt-kubevirt-redfish)):

| Resources | Verbs | What the service uses it for |
|-----------|-------|------------------------------|
| `virtualmachines`, `virtualmachineinstances` (`kubevirt.io`) | `get`, `list`, `watch`, `patch`, `update` | Read VMs for the system list and the power state; edit the VM to attach media |
| Their `status` (`kubevirt.io`) | `get`, `list`, `watch`, `patch` | Read VM status |
| `virtualmachines/start`, `/stop`, `/restart` (`kubevirt.io`) | `create` | Power operations |
| `virtualmachineinstances/pause`, `/unpause` (`subresources.kubevirt.io`) | `create`, `update` | Pause and resume |
| `persistentvolumeclaims` | `get`, `list`, `watch`, `create`, `update`, `patch`, `delete` | Volumes for the virtual media |
| `datavolumes`, `volumeimportsources` (`cdi.kubevirt.io`) | `get`, `list`, `watch`, `create`, `update`, `patch`, `delete` | Download the ISO into a volume |
| `pods`, `services`, `configmaps`, `secrets` | `get`, `list`, `watch`, `create`, `update`, `delete` | Listed in the Red Hat role; the reason is not documented |
| `namespaces`, `storageclasses` | `get`, `list` | Find the VM namespaces and the storage class |

The binding is a `ClusterRoleBinding`, so the account holds these rights in every namespace, not only in `redfish-demo`. The chassis setting in Step 3 limits which VMs the service exposes. The cluster role does not limit them.

## Step 2: Create the demo VMs

Create the `redfish-demo` namespace and two VMs. The VM `demo` carries the label `redfish-enabled: "true"`. The VM `hidden` has no label. Both start from a Fedora container disk.

```sh
oc apply -f manifests/02-demo-vm.yaml
oc wait vm/demo -n redfish-demo --for=condition=Ready --timeout=5m
oc get vm -n redfish-demo
```

The output shows the two VMs:

```text
NAME     AGE   STATUS    READY
demo     13s   Running   True
hidden   12s   Stopped   False
```

Look at the `STATUS` column. `demo` reads `Running` and `hidden` reads `Stopped`.

## Step 3: Create the service configuration

The service reads one configuration file from a Secret. The file names the chassis (namespace `redfish-demo`, VMs labelled `redfish-enabled: "true"`), the one user `admin`, and the storage class for virtual media.

Create a random password in a file that only you can read. The script hashes it with bcrypt and applies the Secret. Neither command prints the password or the hash.

```sh
export REDFISH_PASS_FILE="$HOME/.redfish-demo-pass"
( umask 077; openssl rand -base64 18 | tr -d '/+=\n' > "$REDFISH_PASS_FILE" )
./scripts/apply-config.sh
```

```text
secret/kubevirt-redfish-secret created
```

The output is that one line.

The username and bcrypt hash in this Secret give full control of the VMs the chassis exposes, whatever OpenShift privileges the caller holds ([Red Hat warning](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/postinstallation-configuration#virt-kubevirt-redfish)). Anyone who can read the Secret can read the hash.

## Step 4: Deploy the service and the route

Apply the deployment, the service and the route. The service listens on plain HTTP on port 8443 inside the cluster. The route ends TLS at the cluster router.

```sh
oc apply -f manifests/04-redfish-server.yaml
oc rollout status deploy/kubevirt-redfish -n kubevirt-redfish --timeout=5m
export REDFISH_HOST="$(oc get route kubevirt-redfish -n kubevirt-redfish -o jsonpath='{.spec.host}')"
echo "$REDFISH_HOST"
curl -sk "https://$REDFISH_HOST/redfish/v1/" | jq .
```

```text
deployment "kubevirt-redfish" successfully rolled out
kubevirt-redfish-kubevirt-redfish.apps.sno-v5.ibmcloud.private
{
  "@odata.context": "/redfish/v1/$metadata#ServiceRoot.ServiceRoot",
  "@odata.id": "/redfish/v1/",
  "@odata.type": "#ServiceRoot.v1_0_0.ServiceRoot",
  "Id": "RootService",
  "Name": "Root Service",
  "Systems": {
    "@odata.id": "/redfish/v1/Systems"
  },
  "Chassis": {
    "@odata.id": "/redfish/v1/Chassis"
  },
  "Managers": {
    "@odata.id": "/redfish/v1/Managers"
  }
}
```

The image `registry.redhat.io/container-native-virtualization/kubevirt-redfish-rhel9:v5.0` pulls with the cluster pull secret, so the deployment needs no extra secret. The last command shows the Redfish service root, with a `Systems` link to `/redfish/v1/Systems`. The service root needs no password.

## Step 5: Authenticate and list the systems

Send the user name and password with `curl -K -`. That option reads the credentials from standard input, so the password does not appear in the process list or in your shell history.

```sh
redfish() { printf 'user = "admin:%s"\n' "$(cat "$REDFISH_PASS_FILE")" | curl -sk -K - "$@"; }
curl -sk -o /dev/null -w '%{http_code}\n' "https://$REDFISH_HOST/redfish/v1/Systems"
redfish "https://$REDFISH_HOST/redfish/v1/Systems" | jq .
redfish "https://$REDFISH_HOST/redfish/v1/Systems/redfish-demo.demo" | jq '{Id, Name, PowerState}'
```

```text
401
{
  "@odata.context": "/redfish/v1/$metadata#ComputerSystemCollection.ComputerSystemCollection",
  "@odata.id": "/redfish/v1/Systems",
  "@odata.type": "#ComputerSystemCollection.ComputerSystemCollection",
  "Name": "Computer System Collection",
  "Members": [
    {
      "@odata.id": "/redfish/v1/Systems/redfish-demo.demo"
    }
  ],
  "Members@odata.count": 1
}
{
  "Id": "redfish-demo.demo",
  "Name": "demo",
  "PowerState": "On"
}
```

The first request has no credentials, and the service answers `401`.

<!-- ev: unauthenticated-401 -->

The second lists the systems: one member, `redfish-demo.demo`. The VM `hidden` is absent because it has no `redfish-enabled` label. The third shows `PowerState` of `On`.

## Step 6: Power the VM off and on

The `ComputerSystem.Reset` action powers a system. The system lists seven `ResetType` values in `ResetType@Redfish.AllowableValues`: `On`, `ForceOff`, `GracefulShutdown`, `ForceRestart`, `GracefulRestart`, `Pause` and `Resume`. Red Hat documents only `On`, `ForceOff` and `GracefulShutdown`, and this page uses only those.

<!-- ev: reset-types -->

 Send `ForceOff`, read the VM from both sides, then send `On`.

```sh
BASE="https://$REDFISH_HOST/redfish/v1/Systems/redfish-demo.demo"
redfish -X POST -H 'Content-Type: application/json' -d '{"ResetType":"ForceOff"}' "$BASE/Actions/ComputerSystem.Reset" | jq .
sleep 20
redfish "$BASE" | jq -r .PowerState
oc get vm demo -n redfish-demo
redfish -X POST -H 'Content-Type: application/json' -d '{"ResetType":"On"}' "$BASE/Actions/ComputerSystem.Reset" | jq .
oc wait vm/demo -n redfish-demo --for=condition=Ready --timeout=5m
redfish "$BASE" | jq -r .PowerState
```

The `On` request returns HTTP 200 with this body:

```json
{
  "@odata.context": "/redfish/v1/$metadata#ActionResponse.ActionResponse",
  "@odata.id": "/redfish/v1/Systems/redfish-demo.demo/Actions/ComputerSystem.Reset",
  "@odata.type": "#ActionResponse.v1_0_0.ActionResponse",
  "Id": "Reset",
  "Messages": [
    {
      "Message": "Power action On executed successfully"
    }
  ],
  "Name": "Reset Action",
  "Status": {
    "Health": "OK",
    "State": "Completed"
  }
}
```

The `ForceOff` request returns the same body with the message `Power action ForceOff executed successfully`.

After `ForceOff`, the Redfish `PowerState` reads `Off` and `oc get vm` shows `Stopped`. After `On`, `PowerState` reads `On` again. `ForceOff` sets the `runStrategy` of the VM to `Halted` and `On` sets it to `Always`.

<!-- ev: reset-runstrategy -->

## Step 7: Insert an ISO as virtual media

Power the VM off first and wait until it is `Stopped`.

<!-- ev: running-vm-restart -->

On a running VM, `InsertMedia` returns 202 and edits the VM spec, but the running VM instance does not get the CD drive. The VM then shows a `RestartRequired` condition and the ISO is not usable until the VM restarts.

Then insert the Alpine Linux virtual ISO (about 64 MB). The service creates a PVC named `demo-bootiso-<timestamp>-<n>` in `redfish-demo`, on the storage class from the configuration. A helper pod named `copy-iso-...` copies the ISO into the PVC. The service attaches the PVC to the VM as a SATA CD drive named `cdrom0`. No DataVolume is created. The PVC is 10Gi because the file storage class rounds up the 3Gi set in the configuration.

```sh
redfish -X POST -H 'Content-Type: application/json' -d '{"ResetType":"ForceOff"}' "$BASE/Actions/ComputerSystem.Reset" >/dev/null
oc wait vm/demo -n redfish-demo --for=jsonpath='{.status.printableStatus}'=Stopped --timeout=2m
ISO=https://dl-cdn.alpinelinux.org/alpine/v3.22/releases/x86_64/alpine-virt-3.22.0-x86_64.iso
redfish -i -X POST -H 'Content-Type: application/json' -d "{\"Image\":\"$ISO\"}" "$BASE/VirtualMedia/Cd/Actions/VirtualMedia.InsertMedia" | head -1
oc get pvc,pod -n redfish-demo
until [ "$(redfish "$BASE/VirtualMedia/Cd" | jq -r .Inserted)" = "true" ]; do sleep 10; done
redfish "$BASE/VirtualMedia/Cd" | jq '{Id, Inserted, WriteProtected}'
oc get vm demo -n redfish-demo -o jsonpath='{.spec.template.spec.volumes[*].name}{"\n"}'
oc get pod -n redfish-demo -o name | grep copy-iso
```

The output right after the insert request shows the status line, then the PVC and the pods. The PVC is `Pending`, the `copy-iso` pod is created next to it, and the `virt-launcher` pod of the stopped VM is still `Terminating`:

```text
HTTP/1.1 202 Accepted
NAME                                                   STATUS    VOLUME   CAPACITY   ACCESS MODES   STORAGECLASS       VOLUMEATTRIBUTESCLASS   AGE
persistentvolumeclaim/demo-bootiso-1794595510-807785   Pending                                      ibmc-vpc-file-vm   <unset>                 0s

NAME                                                     READY   STATUS        RESTARTS   AGE
pod/copy-iso-demo-bootiso-1794595510-807785-1794595510   0/1     Pending       0          0s
pod/virt-launcher-demo-hmw84                             3/3     Terminating   0          25s
```

The `202 Accepted` response is a Redfish `Task`. The `Inserted` loop ends when the PVC binds, which took 83 seconds. When the loop ends, the `VirtualMedia/Cd` resource shows:

```json
{
  "Id": "Cd",
  "Inserted": true,
  "WriteProtected": true
}
```

The VM lists the volumes `rootdisk cdrom0`, and the last command prints the name of the `copy-iso` pod, which was still `Running` at that point.

<!-- ev: insert-media -->

`Inserted` becomes `true` when the PVC binds. That happens before the copy pod has finished copying the ISO. Before you boot the VM from the ISO, run `oc get pod -n redfish-demo` and wait until the `copy-iso` pod is gone or shows `Completed`.

<!-- ev: inserted-before-copy -->

## Step 8: Eject the ISO

Detach the ISO and check that the VM no longer has the volume. `EjectMedia` takes an empty JSON body, returns HTTP 200, and deletes the PVC and the helper pod. Ejecting while the helper pod is still copying works. The persistent volume behind the PVC is reclaimed within about 40 seconds.

<!-- ev: eject-deletes-pvc -->

```sh
redfish -i -X POST -H 'Content-Type: application/json' -d '{}' "$BASE/VirtualMedia/Cd/Actions/VirtualMedia.EjectMedia" | head -1
redfish "$BASE/VirtualMedia/Cd" | jq '{Inserted}'
oc get vm demo -n redfish-demo -o jsonpath='{.spec.template.spec.volumes[*].name}{"\n"}'
oc get pvc,pod -n redfish-demo
```

The output right after the eject request shows the PVC and the helper pod as `Terminating`:

```text
HTTP/1.1 200 OK
{
  "Inserted": false
}
rootdisk
NAME                                                   STATUS        VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS       VOLUMEATTRIBUTESCLASS   AGE
persistentvolumeclaim/demo-bootiso-1794595510-807785   Terminating   pvc-6100e786-7c02-4be5-9b66-d44a57a9e129   10Gi       RWO            ibmc-vpc-file-vm   <unset>                 84s

NAME                                                     READY   STATUS        RESTARTS   AGE
pod/copy-iso-demo-bootiso-1794595510-807785-1794595510   1/1     Terminating   0          84s
```

`Inserted` reads `false` and the VM lists only `rootdisk`. The PVC and the helper pod are gone within about 45 seconds. Run `oc get pvc,pod -n redfish-demo` again after that time: it prints `No resources found in redfish-demo namespace.`

## Optional: Tighter permissions

The cluster role in Step 1 grants rights on every namespace. A namespaced Role in `redfish-demo`, with a small ClusterRole for the two cluster-scoped reads (`namespaces` and `storageclasses`, `get` and `list`), was enough for listing, `ForceOff`, `On`, `InsertMedia` and `EjectMedia`. The Role holds the same rules as the cluster role, without the two cluster-scoped ones.

<!-- ev: tighter-permissions -->

```sh
oc delete clusterrolebinding kubevirt-redfish-binding
oc apply -f manifests/05-tighter-permissions.yaml
oc rollout restart deploy/kubevirt-redfish -n kubevirt-redfish
oc rollout status deploy/kubevirt-redfish -n kubevirt-redfish --timeout=5m
redfish "https://$REDFISH_HOST/redfish/v1/Systems" | jq '."Members@odata.count"'
```

The output is:

```text
clusterrolebinding.rbac.authorization.k8s.io "kubevirt-redfish-binding" deleted
role.rbac.authorization.k8s.io/kubevirt-redfish-ns created
rolebinding.rbac.authorization.k8s.io/kubevirt-redfish-ns created
clusterrole.rbac.authorization.k8s.io/kubevirt-redfish-reads created
clusterrolebinding.rbac.authorization.k8s.io/kubevirt-redfish-reads created
deployment.apps/kubevirt-redfish restarted
Waiting for deployment "kubevirt-redfish" rollout to finish: 1 old replicas are pending termination...
Waiting for deployment "kubevirt-redfish" rollout to finish: 1 old replicas are pending termination...
deployment "kubevirt-redfish" successfully rolled out
1
```

The count is `1`. The service restarts so that it reads with the new rights. To remove these objects, run `oc delete clusterrolebinding kubevirt-redfish-reads` and `oc delete clusterrole kubevirt-redfish-reads` before the clean-up in Next steps. The Role and RoleBinding go with the namespace. After this section, the `kubevirt-redfish-binding` delete in Next steps returns `NotFound`; the other deletes still run.

## Next steps

Clean up. Delete the demo namespace, the service namespace, the cluster role and its binding, and the password file. Then check that nothing remains.

```sh
oc delete namespace redfish-demo kubevirt-redfish --wait=true
oc delete clusterrolebinding kubevirt-redfish-binding
oc delete clusterrole kubevirt-redfish-role
shred -u "$REDFISH_PASS_FILE" 2>/dev/null || rm "$REDFISH_PASS_FILE"
unset REDFISH_PASS_FILE REDFISH_HOST BASE ISO
oc get ns,clusterrole,clusterrolebinding -o name | grep -c redfish
```

The last command prints `0` on a clean run.

Where to go next:

- Power and media control is the basis of virtualized control planes, where the control plane nodes of a cluster run as VMs and a provisioning tool reaches them through Redfish. See [Red Hat: release notes for edge computing](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-edge-computing_release-notes).
- Read the [Red Hat KubeVirt Redfish procedure](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/postinstallation-configuration#virt-kubevirt-redfish) for the table of supported endpoints, including the boot settings `PATCH` that this page does not use.

## Where these come from

- Redfish standard (DMTF): [https://www.dmtf.org/standards/redfish](https://www.dmtf.org/standards/redfish)
- Red Hat: Configuring KubeVirt Redfish for VM management: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/postinstallation-configuration#virt-kubevirt-redfish](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/postinstallation-configuration#virt-kubevirt-redfish)
- Red Hat: OpenShift Virtualization 5.0 release notes, new features: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-new_virt-5-0-release-notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/virtualization/release-notes#virt-5-0-new_virt-5-0-release-notes)
- Red Hat: OpenShift 5.0 release notes, edge computing: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-edge-computing_release-notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-edge-computing_release-notes)
