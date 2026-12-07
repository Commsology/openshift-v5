# Live migrate a VM between OpenShift clusters with MTV

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Move a running VM between two OpenShift 5.0 clusters in one IBM Cloud VPC with an MTV live plan, prove the guest kept its state, and move it back.

Time: 90 minutes

By the end of this tutorial you will have:

- the two feature settings that cross-cluster live migration needs, checked on each cluster
- a VPC network path between the clusters: reserved IP addresses bound to each management network interface, and security group rules
- a migration network created on both clusters and given to OpenShift Virtualization
- an MTV provider on one cluster for the other, and a live plan in each direction
- proof that the guest kept its boot ID and a file checksum, and a measurement of the pause
- a clean-up that removes every object the page created, in the VPC and on both clusters

![One VPC with two zones, one above the other. In zone eu-de-1 the source cluster holds the running VM xlm-vm1, the migration network on virt-handler, the management VNI with four reserved IPs, a security group and MTV with the plan xlm-plan. In zone eu-de-3 the destination cluster has the same migration network, VNI and security group, the API server and the VM after the move. The VM copy runs between the two VNIs over the migration network; MTV reaches the destination API server on port 6443.](images/mtv-cross-cluster-live.drawio.svg)

[Download the diagram](images/mtv-cross-cluster-live.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels were already there.

1. Four reserved IP addresses bound to the management VNI of each cluster, and the security group rules that admit ports 9185, 32768-60999 and 6443 (step 2).
2. The migration network, a NetworkAttachmentDefinition on each cluster, given to OpenShift Virtualization (step 3).
3. The MTV provider for the destination cluster, and the live plan `xlm-plan` on the source cluster (steps 4 and 6).
4. The VM `xlm-vm1`, running on the source cluster before the move and on the destination cluster after it (steps 5 to 8).

## Terms used in this page

- **Cross-cluster live migration**: moving a running VM to a different cluster while it keeps running. KubeVirt calls it decentralized live migration.
- **Migration Toolkit for Virtualization (MTV)**: the operator, based on the Forklift project, that moves VMs into OpenShift Virtualization. Plan type `live` moves a VM between two OpenShift clusters.
- **Provider**: the MTV resource that holds the address and credentials of a cluster. The provider `host` is the cluster MTV runs on.
- **Plan**: the MTV resource that names the VMs to move, the maps to use and the migration type in `spec.type`.
- **VMIM**: a `VirtualMachineInstanceMigration`, the KubeVirt object that represents one migration. A cross-cluster migration has one on each cluster.
- **Migration network**: a secondary network that carries the memory and disk copy between the clusters, set in the `HyperConverged` resource.
- **NAD**: a `NetworkAttachmentDefinition`, the object that describes a secondary network that pods can join.
- **VNI**: a virtual network interface, the VPC object that sits between a server and its subnet and owns the addresses the VPC delivers to the server.
- **Reserved IP**: an address in a VPC subnet that is set aside, so that nothing else uses it. A VNI can bind it.

## Before you begin

You need two single-node OpenShift 5.0.1 clusters in one IBM Cloud VPC, each with OpenShift Virtualization 5.0, MTV 5.0 and LVM Storage 5.0:

| Item | Source cluster | Destination cluster |
|---|---|---|
| Cluster | your source cluster | your destination cluster |
| Zone | eu-de-1 | eu-de-3 |
| Management subnet | `<SRC_SUBNET_NAME>`, 10.243.0.0/24 | `<DST_SUBNET_NAME>`, 10.243.128.0/24 |
| Management VNI | `<SRC_VNI_NAME>` | `<DST_VNI_NAME>` |
| Security group | `<SRC_SG_NAME>` | `<DST_SG_NAME>` |
| Storage class | `lvms-vg1` | `lvms-vg1` |

Table 1. The two clusters used on this page. The commands read the names in angle brackets from the variables you set in this section.

Both clusters are in one VPC and one resource group. The network ACL of the VPC already allows traffic between the two subnets, so only security group rules are missing.

Set the values the commands use. Each `oc` command passes its kubeconfig explicitly, so a command cannot run on the wrong cluster. Replace the paths with yours.

```sh
export SRC=<path to the sno-v5 kubeconfig>
export DST=<path to the sno-v5b kubeconfig>
export IBMCLOUD_HOME=<your IBM Cloud CLI home folder>
export SRC_SUBNET_NAME=<management subnet name of the source cluster>
export DST_SUBNET_NAME=<management subnet name of the destination cluster>
export SRC_VNI_NAME=<management VNI name of the source cluster>
export DST_VNI_NAME=<management VNI name of the destination cluster>
export SRC_SG_NAME=<security group name of the source cluster>
export DST_SG_NAME=<security group name of the destination cluster>
```

Target the resource group that owns the VPC. `ibmcloud is` lists only the resources of the targeted group, so the lookups in step 2 find nothing in any other group:

```sh
ibmcloud target -g <resource group>
```

- `oc` 5.0 and `virtctl`, plus `jq`, `envsubst` and `ssh-keygen` on your workstation.
- `cluster-admin` on both clusters.
- The `ibmcloud` CLI, logged in to the account that owns the VPC, with the `vpc-infrastructure` plugin and `IBMCLOUD_HOME` set.
- Both clusters have `ibmcloud.private` API names that your workstation resolves, for example over the IBM Cloud VPN.

**Support status.** Red Hat labelled cross-cluster live migration a Technology Preview feature in OpenShift Virtualization 4.20: "Cross-cluster live migration is a Technology Preview feature only. Technology Preview features are not supported with Red Hat production service level agreements (SLAs)." ([4.20 guide](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html-single/virtualization/index#virt-enabling-cclm-for-vms)). The [OpenShift 5.0 section on the cross-cluster migration network](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-configuring-cross-cluster-live-migration-network) and the [MTV 5.0 live migration chapter](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index#assembly_live-migration_mtv) carry no Technology Preview label and no statement that the feature is generally available. Upstream, the KubeVirt feature gate `DecentralizedLiveMigration` is Alpha ([VEP 24](https://github.com/kubevirt/enhancements/issues/24)). Confirm the support status with Red Hat before you use the feature in production.

<!-- ev: support-status -->

Run the commands from `tutorials/mtv-cross-cluster-live`. Download the files for this tutorial from this page: [openshift-v5-mtv-cross-cluster-live.tar.gz](../../openshift-v5-mtv-cross-cluster-live.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check the feature settings on both clusters

Cross-cluster live migration needs the KubeVirt gate `DecentralizedLiveMigration` on both clusters and the MTV setting `feature_ocp_live_migration` set to `true`. The OpenShift Virtualization 5.0 guide has no step for the gate, and the MTV 5.0 guide does not mention the setting, so read both from each cluster.

```sh
for KC in $SRC $DST; do
  oc --kubeconfig $KC get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.featureGates}{"\n"}'
  oc --kubeconfig $KC get kubevirt -n openshift-cnv -o jsonpath='{.items[0].spec.configuration.developerConfiguration.featureGates}{"\n"}'
  oc --kubeconfig $KC get forkliftcontroller forklift-controller -n openshift-mtv -o jsonpath='{.spec.feature_ocp_live_migration}{"\n"}'
done
```

```text
["CPUManager","DecentralizedLiveMigration","DeclarativeHotplugVolumes","ExternalNetResourceInjection","HostDevices","HypervStrictCheck","KubevirtSeccompProfile","RebootPolicy","Snapshot","Template"]
true
(first line of each cluster is empty: HyperConverged feature gates are empty)
```

On both clusters the `HyperConverged` feature gates are empty, the KubeVirt gate list contains `DecentralizedLiveMigration`, and the MTV setting is `true`. Nothing needs changing.

<!-- ev: feature-gates -->

If a cluster shows a different result, [Red Hat's 4.20 procedure](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html-single/virtualization/index#virt-enabling-cclm-for-vms) sets both.

## Step 2: Open the VPC path between the clusters

The two clusters exchange three kinds of traffic on their management networks:

- The two KubeVirt synchronization controllers talk on TCP port 9185.
- The `virt-handler` pods open random data ports for the memory and disk copy. Linux picks them from the range 32768-60999.
- MTV on the source cluster calls the destination cluster API server on TCP port 6443. The source security group already allows 6443 from the destination management subnet.

The VPC delivers traffic only to an address that is bound to a VNI. So the migration network gets four addresses on each management subnet, reserved and bound to the management VNI of that cluster. Four cover one for `virt-handler`, one for the synchronization controller and two spare. Without the binding, the VPC drops the packets.

<!-- ev: network-recipe -->

Look up the IDs by name:

```sh
export SRC_SUBNET=$(ibmcloud is subnets --output json | jq -r --arg n "$SRC_SUBNET_NAME" '.[] | select(.name==$n) | .id')
export DST_SUBNET=$(ibmcloud is subnets --output json | jq -r --arg n "$DST_SUBNET_NAME" '.[] | select(.name==$n) | .id')
export SRC_VNI=$(ibmcloud is virtual-network-interfaces --output json | jq -r --arg n "$SRC_VNI_NAME" '.[] | select(.name==$n) | .id')
export DST_VNI=$(ibmcloud is virtual-network-interfaces --output json | jq -r --arg n "$DST_VNI_NAME" '.[] | select(.name==$n) | .id')
export SRC_SG=$(ibmcloud is security-groups --output json | jq -r --arg n "$SRC_SG_NAME" '.[] | select(.name==$n) | .id')
export DST_SG=$(ibmcloud is security-groups --output json | jq -r --arg n "$DST_SG_NAME" '.[] | select(.name==$n) | .id')
echo $SRC_SUBNET $DST_SUBNET $SRC_VNI $DST_VNI $SRC_SG $DST_SG
```

```text
02b7-830ce0e2-... 02d7-06032e83-... 02b7-7afc15f5-... 02d7-2749c8b8-... r010-188d0ed6-... r010-0a492bef-...
```

Six IDs print, none empty. Reserve the addresses and bind them:

```sh
for N in 200 201 202 203; do
  IP=$(ibmcloud is subnet-reserved-ip-create $SRC_SUBNET --name sno-v5x-mig-v5-ip-$N --address 10.243.0.$N --output json | jq -r .id)
  ibmcloud is virtual-network-interface-reserved-ip-bind $SRC_VNI $IP
  IP=$(ibmcloud is subnet-reserved-ip-create $DST_SUBNET --name sno-v5x-mig-v5b-ip-$N --address 10.243.128.$N --output json | jq -r .id)
  ibmcloud is virtual-network-interface-reserved-ip-bind $DST_VNI $IP
done
```

```text
Binding reserved IP 02d7-3c8f8071-... to virtual network interface 02d7-2749c8b8-... ...

ID              02d7-3c8f8071-...
Address         10.243.128.201
Name            sno-v5x-mig-v5b-ip-201
Resource Type   subnet_reserved_ip
(one block like this for each of the eight addresses)
```

Add the security group rules. Each side allows ports 9185 and 32768-60999 from the management subnet of the other side, and the destination security group allows 6443 from the source management subnet.

```sh
ibmcloud is security-group-rule-add $SRC_SG inbound tcp --port-min 9185 --port-max 9185 --remote 10.243.128.0/24 --name sno-v5x-mig-sync-from-v5b
ibmcloud is security-group-rule-add $SRC_SG inbound tcp --port-min 32768 --port-max 60999 --remote 10.243.128.0/24 --name sno-v5x-mig-data-from-v5b
ibmcloud is security-group-rule-add $DST_SG inbound tcp --port-min 9185 --port-max 9185 --remote 10.243.0.0/24 --name sno-v5x-mig-sync-from-v5
ibmcloud is security-group-rule-add $DST_SG inbound tcp --port-min 32768 --port-max 60999 --remote 10.243.0.0/24 --name sno-v5x-mig-data-from-v5
ibmcloud is security-group-rule-add $DST_SG inbound tcp --port-min 6443 --port-max 6443 --remote 10.243.0.0/24 --name sno-v5x-mig-api-from-v5-mgmt
```

```text
Creating rule for security group r010-188d0ed6-... ...
ID                     r010-fd1fb77c-...
Direction              inbound
Protocol               tcp
Min destination port   9185
Max destination port   9185
Name                   sno-v5x-mig-sync-from-v5b
Remote                 10.243.128.0/24
(one block like this for each of the five rules)
```

Check the result:

```sh
ibmcloud is virtual-network-interface-reserved-ips $SRC_VNI
ibmcloud is virtual-network-interface-reserved-ips $DST_VNI
ibmcloud is security-group-rules $DST_SG
```

```text
ID                                          Address          Name
02b7-b2cb5121-...   10.243.0.5       sno-v5-host1-vni-pci1-ip
02b7-4ea73c24-...   10.243.0.200     sno-v5x-mig-v5-ip-200
...                 10.243.0.201 to .203
(sno-v5b VNI: 10.243.128.17 plus sno-v5x-mig-v5b-ip-200 to 203)

ID          Direction   Remote            Protocol                        Name
r010-...    inbound     10.243.0.0/24     tcp Ports:Min=9185,Max=9185     sno-v5x-mig-sync-from-v5
r010-...    inbound     10.243.0.0/24     tcp Ports:Min=32768,Max=60999   sno-v5x-mig-data-from-v5
r010-...    inbound     10.243.0.0/24     tcp Ports:Min=6443,Max=6443     sno-v5x-mig-api-from-v5-mgmt
```

Each VNI lists the four `sno-v5x-mig-` addresses, and the destination security group rules include the three new ones.

<!-- ev: sg-ports -->

## Step 3: Create the migration network on both clusters

A running VM copies its memory and disk between two `virt-handler` pods. By default each pod uses its pod address, and pod addresses of two separate clusters do not route to each other. A secondary network on the management network interface gives each `virt-handler` an address that the VPC delivers.

The NAD uses the `ipvlan` plugin in `l2` mode on `br-ex`, with `whereabouts` handing out addresses from the reserved range and a route to the other cluster's management subnet. Two choices matter:

<!-- ev: ipvlan-not-macvlan -->
- **ipvlan, not macvlan.** A macvlan pod gets its own MAC address. The VPC drops frames from a MAC address it did not assign, so ARP gets no answer and the pod reports "No route to host". ipvlan shares the MAC address of the network card, which the VPC knows.
<!-- ev: whereabouts-not-static -->
- **A whereabouts range, not one static address.** Both `virt-handler` and `virt-synchronization-controller` attach the migration NAD. A static address gives both pods the same IP, and the synchronization controller stays in `ContainerCreating` with "address already in use". A range gives each pod its own address.

Apply the NAD on each cluster and set it as the migration network:

```sh
oc --kubeconfig $SRC apply -f manifests/01-nad-mig-v5.yaml
oc --kubeconfig $DST apply -f manifests/02-nad-mig-v5b.yaml
for KC in $SRC $DST; do
  oc --kubeconfig $KC patch hyperconverged kubevirt-hyperconverged -n openshift-cnv --type merge -p '{"spec":{"virtualization":{"liveMigrationConfig":{"network":"sno-v5x-mig-net"}}}}'
done
```

```text
networkattachmentdefinition.k8s.cni.cncf.io/sno-v5x-mig-net created
networkattachmentdefinition.k8s.cni.cncf.io/sno-v5x-mig-net created
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
```

In OpenShift 5.0 the field is `spec.virtualization.liveMigrationConfig`, not `spec.liveMigrationConfig`.

`virt-handler` and the synchronization controller read the network when they start, so restart them on both clusters:

```sh
for KC in $SRC $DST; do
  oc --kubeconfig $KC delete pod -n openshift-cnv -l kubevirt.io=virt-handler
  oc --kubeconfig $KC delete pod -n openshift-cnv -l kubevirt.io=virt-synchronization-controller
done
```

```text
pod "virt-handler-bgqgx" deleted from openshift-cnv namespace
pod "virt-synchronization-controller-5474c58b86-hj5vc" deleted from openshift-cnv namespace
pod "virt-handler-q72k2" deleted from openshift-cnv namespace
pod "virt-synchronization-controller-cbf487875-zzgpm" deleted from openshift-cnv namespace
```

The operator takes about two minutes to start the new pods. Wait for them, then check that the new `virt-handler` and synchronization controller pods have the `migration0` interface from the NAD. A pod that started before the change has no `migration0` interface. The command prints one line per pod, with the address that whereabouts assigned to `migration0`:

```sh
for KC in $SRC $DST; do
  oc --kubeconfig $KC wait pod -n openshift-cnv -l 'kubevirt.io in (virt-handler,virt-synchronization-controller)' --for=condition=Ready --timeout=5m
  oc --kubeconfig $KC get pods -n openshift-cnv -l 'kubevirt.io in (virt-handler,virt-synchronization-controller)' -o json | jq -r '.items[] | .metadata.name + " " + ((.metadata.annotations["k8s.v1.cni.cncf.io/network-status"] | fromjson | map(select(.interface=="migration0") | .ips[0]) | first) // "no migration0")'
done
```

```text
pod/virt-handler-s8xqc condition met
pod/virt-synchronization-controller-cbf487875-kl6ql condition met
virt-handler-s8xqc 10.243.0.200
virt-synchronization-controller-cbf487875-kl6ql 10.243.0.201
pod/virt-handler-9jx6z condition met
pod/virt-synchronization-controller-cbf487875-j8l6z condition met
virt-handler-9jx6z 10.243.128.200
virt-synchronization-controller-cbf487875-j8l6z 10.243.128.201
```

Each of the four pods lists an address from the range of its cluster. Whereabouts assigns the addresses from the range, so the values on your clusters can differ from this example. Addresses that stay unused are free for other pods. A pod with `no migration0` started before the network was set. Delete it so that it restarts.

<!-- ev: migration-network -->

## Step 4: Give MTV on the source cluster access to the destination cluster

The plan runs on the source cluster, so MTV there needs a provider for the destination cluster. The provider holds the API address of the destination cluster and the token of a service account. The `live-migration-role` cluster role is the role from the [OpenShift 5.0 guide](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-creating-long-lived-account-and-token_virt-about-mtv-providers). It lets the account create the VM, its disks and its migration object on the destination cluster. The manifest `manifests/04-provider-sno-v5b.yaml` names the provider `sno-v5b`, its secret `sno-v5b-provider-secret` and the API address of the destination cluster. Change the address to yours. The clean-up deletes the provider and the secret by these names.

Create the tutorial namespace on both clusters. The VM lives in it on the source cluster, and the service account lives in it on the destination cluster. Then create the role, the account, the binding and the token secret on the destination cluster:

```sh
oc --kubeconfig $SRC apply -f manifests/00-namespace.yaml
oc --kubeconfig $DST apply -f manifests/00-namespace.yaml
oc --kubeconfig $DST apply -f manifests/03-rbac.yaml
```

```text
namespace/xlm-demo created
namespace/xlm-demo created
clusterrole.rbac.authorization.k8s.io/live-migration-role created
serviceaccount/sno-v5x-mig-sa created
clusterrolebinding.rbac.authorization.k8s.io/sno-v5x-mig-live-migration created
secret/sno-v5x-mig-sa-token created
```

Create the provider secret on the source cluster from the token and the cluster root certificate of the destination cluster, then the provider. The token and the certificate stay in your shell and never go into a file in this repository.

```sh
TOKEN=$(oc --kubeconfig $DST get secret sno-v5x-mig-sa-token -n xlm-demo -o jsonpath='{.data.token}' | base64 -d)
CACERT=$(oc --kubeconfig $DST get configmap kube-root-ca.crt -n openshift-config -o jsonpath='{.data.ca\.crt}')
oc --kubeconfig $SRC create secret generic sno-v5b-provider-secret -n openshift-mtv \
  --from-literal=token="$TOKEN" --from-literal=url=<API address of the destination cluster> --from-literal=cacert="$CACERT"
unset TOKEN CACERT
oc --kubeconfig $SRC apply -f manifests/04-provider-sno-v5b.yaml
oc --kubeconfig $SRC get provider -n openshift-mtv
```

```text
secret/sno-v5b-provider-secret created
provider.forklift.konveyor.io/sno-v5b created
NAME      TYPE        STATUS    READY   CONNECTED   INVENTORY   URL                                         AGE
host      openshift   Ready     True    True        True                                                    45h
sno-v5b   openshift   Staging           True                    https://api.sno-v5b.ibmcloud.private:6443   0s
(15 seconds later: sno-v5b   openshift   Ready   True   True   True)
```

The provider shows `Staging` right after the apply and `Ready` about 15 seconds later. Run the last command again until the `READY` column shows `True` for the destination provider. If the provider cannot connect, the destination security group is missing the 6443 rule from step 2.

<!-- ev: provider-ready -->

## Step 5: Create the test VM on the source cluster

The VM is a Fedora guest with two cores and 2 GiB of memory, and a 10 GiB block disk on `lvms-vg1`. At first boot, cloud-init writes three things that a migration must not change: a 20 MB random file with its checksum, a text marker, and a service that appends one line every 0.1 seconds to a log. Each log line holds the time with fractions of a second and the boot ID, so a restart would show as a second boot ID, and a pause would show as a gap in the time.

```sh
ssh-keygen -t ed25519 -N '' -f ./xlm-key -q
export SSH_PUB_KEY="$(cat ./xlm-key.pub)"
envsubst '$SSH_PUB_KEY' < manifests/05-vm-xlm-vm1.yaml | oc --kubeconfig $SRC apply -f -
oc --kubeconfig $SRC wait vm/xlm-vm1 -n xlm-demo --for=condition=Ready --timeout=10m
oc --kubeconfig $SRC get vmi -n xlm-demo
```

```text
virtualmachine.kubevirt.io/xlm-vm1 created
virtualmachine.kubevirt.io/xlm-vm1 condition met
NAME      AGE   PHASE     IP             NODENAME                               READY
xlm-vm1   87s   Running   10.128.0.250   sno-v5-host1.sno-v5.ibmcloud.private   True
```

Record the boot ID, the marker and the checksum inside the guest. If ssh reports `connection refused`, wait 30 seconds and run it again.

<!-- ev: ssh-retry -->

```sh
ssh_vm() { KUBECONFIG="$1" virtctl ssh fedora@vm/xlm-vm1 -n xlm-demo -i ./xlm-key -t "-o IdentitiesOnly=yes" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$2"; }
ssh_vm $SRC 'cat /proc/sys/kernel/random/boot_id; sudo cat /root/marker.txt; sudo sha256sum -c /root/marker.sha256'
```

The helper sets the kubeconfig through `KUBECONFIG`, because `virtctl ssh` ignores `--kubeconfig` and falls back to your default kubeconfig. `IdentitiesOnly=yes` makes ssh offer only the tutorial key, so keys in your ssh agent cannot cause "Too many authentication failures". `UserKnownHostsFile=/dev/null` keeps the VM's host key out of your `~/.ssh/known_hosts`. ssh prints a `Warning: Permanently added` line before each result. The outputs on this page omit it. The commands read `/root` with `sudo`, because the `fedora` user cannot read it.

```text
5a04de49-4140-45b1-906b-aa8e873eb78f
xlm-marker-1
/root/marker.bin: OK
```

Note the boot ID. The marker reads `xlm-marker-1` and the checksum check reports `OK`.

<!-- ev: vm-create -->

The test VM uses a `masquerade` interface on the pod network, a cores-and-memory definition and a block disk on RWO storage. A VM that uses a cluster-scoped instance type or preference needs the same instance type or preference on the destination cluster first.

## Step 6: Live migrate the VM to the destination cluster

The maps tell MTV how to translate the VM's settings on the other side. The network map sends the pod network to the pod network. The source is `{type: pod}` with no name, because the pod network has no name: giving it one fails with "Source network has ambiguous ref". The storage map sends `lvms-vg1` to `lvms-vg1` as `ReadWriteOnce`. A live migration copies the disk over the network into a new, empty volume, so the disk does not need to be shared.

The plan has type `live`. The source provider is `host` (this cluster) and the destination provider is the one from step 4. Apply the maps and the plan, then wait for the plan to become ready:

```sh
oc --kubeconfig $SRC apply -f manifests/06-maps-plan.yaml
oc --kubeconfig $SRC wait plan/xlm-plan -n openshift-mtv --for=condition=Ready --timeout=5m
```

```text
networkmap.forklift.konveyor.io/xlm-netmap created
storagemap.forklift.konveyor.io/xlm-storagemap created
plan.forklift.konveyor.io/xlm-plan created
plan.forklift.konveyor.io/xlm-plan condition met
```

Start the migration and watch it from three places:

```sh
oc --kubeconfig $SRC apply -f manifests/07-migration.yaml
oc --kubeconfig $SRC get migration xlm-migration -n openshift-mtv -w
```

Press Ctrl+C when the migration shows as complete. Then list the migration object and the VM on the destination cluster:

```sh
oc --kubeconfig $DST get vmim,vm -n xlm-demo
```

```text
migration.forklift.konveyor.io/xlm-migration created
NAME            READY   RUNNING   SUCCEEDED   FAILED   AGE
xlm-migration   True    True                           0s
xlm-migration   True    True                           9s
xlm-migration   True    True                           21s
xlm-migration   True              True                 30s

NAME                                                         PHASE       VMI
virtualmachineinstancemigration.kubevirt.io/forklift-sdjnd   Succeeded   xlm-vm1

NAME                                 AGE   STATUS    READY
virtualmachine.kubevirt.io/xlm-vm1   24s   Running   True
```

The source VMIM on the source cluster is gone once the move completes, so read the migration addresses from the VMIM on the destination cluster:

```sh
oc --kubeconfig $DST get vmim -n xlm-demo -o json | jq -c '[.items[0] | .. | (.targetNodeAddress?, .syncAddress?) | select(. != null)]'
```

```text
["10.243.128.200","10.243.0.201:9185"]
```

The plan took 29 seconds in one run and about 30 seconds in another. The memory and disk copy took about four seconds.

<!-- ev: timings -->

The target node address and the synchronization address come from the migration ranges of step 3, not from the pod network (10.128.0.0/14). They show that the traffic used the migration network.

<!-- ev: migration-addresses -->

## Step 7: Verify the VM on the destination cluster

Check that the VM runs on the destination cluster and is stopped on the source cluster, then read the guest state:

```sh
oc --kubeconfig $DST get vmi -n xlm-demo
oc --kubeconfig $SRC get vm,vmi -n xlm-demo
ssh_vm $DST 'cat /proc/sys/kernel/random/boot_id; sudo cat /root/marker.txt; sudo sha256sum -c /root/marker.sha256; uptime -p'
```

```text
NAME      AGE   PHASE     IP             NODENAME                                 READY
xlm-vm1   26s   Running   10.128.0.186   sno-v5b-host1.sno-v5b.ibmcloud.private   True
NAME                                 AGE     STATUS    READY
virtualmachine.kubevirt.io/xlm-vm1   3m27s   Stopped   False
5a04de49-4140-45b1-906b-aa8e873eb78f
xlm-marker-1
/root/marker.bin: OK
up 1 minute
```

The VMI on the destination cluster is `Running`. The VM on the source cluster is `Stopped` and its VMI is gone. The DataVolume and the PVC stay behind on the source cluster until the VM is deleted in step 8. The boot ID is the same as in step 5, so the guest did not restart. `marker.txt` reads `xlm-marker-1` and the checksum check reports `OK`.

<!-- ev: guest-state-kept -->

The counter log has a line every 0.1 seconds, so a gap between two lines is a pause of the guest. List the gaps longer than 0.3 seconds, the largest gap and the boot IDs in the log:

```sh
ssh_vm $DST "sudo awk 'NR>1 {d=\$1-p; if (d>m) m=d; if (d>0.3) print \"gap of\", d, \"s at\", \$1} {p=\$1} END {print NR, \"lines, largest gap\", m, \"s\"}' /var/log/xlm-counter.log; sudo cut -d' ' -f2 /var/log/xlm-counter.log | sort -u"
```

```text
1082 lines, largest gap 0.156722 s
5a04de49-4140-45b1-906b-aa8e873eb78f
```

The largest gap is the pause. A normal gap is 0.1 seconds plus the time to run the loop. KubeVirt ends the pause within its downtime limit of 900 milliseconds by default, so a gap longer than a second points to a stall in the guest. The log shows one boot ID. The largest gap was 0.157 seconds.

<!-- ev: pauses -->

## Step 8: Migrate the VM back to the source cluster

The reverse plan runs on the source cluster as well. This time the source provider is the destination cluster and the destination provider is `host`.

The stopped VM `xlm-vm1` still exists on the source cluster, and it is the target name of the reverse move. Delete it first. Without the deletion the reverse plan reports "Target VM already exists" and never becomes ready. The DataVolume and the PVC go with the VM.

<!-- ev: target-vm-exists -->

```sh
oc --kubeconfig $SRC delete vm xlm-vm1 -n xlm-demo
oc --kubeconfig $SRC apply -f manifests/08-maps-plan-reverse.yaml
oc --kubeconfig $SRC wait plan/xlm-plan-rev -n openshift-mtv --for=condition=Ready --timeout=5m
oc --kubeconfig $SRC apply -f manifests/09-migration-reverse.yaml
oc --kubeconfig $SRC get migration xlm-migration-rev -n openshift-mtv -w
```

```text
virtualmachine.kubevirt.io "xlm-vm1" deleted from xlm-demo namespace
plan.forklift.konveyor.io/xlm-plan-rev condition met
migration.forklift.konveyor.io/xlm-migration-rev created
NAME                READY   RUNNING   SUCCEEDED   FAILED   AGE
xlm-migration-rev   True    True                           1s
xlm-migration-rev   True    True                           16s
xlm-migration-rev   True              True                 31s
```

Press Ctrl+C when the migration shows as complete. The reverse plan took 31 seconds in one run and about 30 seconds in another. Read the guest state again. The gap check reads the whole counter log, so it now reports the largest pause over both moves:

```sh
oc --kubeconfig $SRC get vmi -n xlm-demo
ssh_vm $SRC "cat /proc/sys/kernel/random/boot_id; sudo cat /root/marker.txt; sudo sha256sum -c /root/marker.sha256; sudo awk 'NR>1 {d=\$1-p; if (d>m) m=d; if (d>0.3) print \"gap of\", d, \"s at\", \$1} {p=\$1} END {print NR, \"lines, largest gap\", m, \"s\"}' /var/log/xlm-counter.log"
```

```text
NAME      AGE   PHASE     IP             NODENAME                               READY
xlm-vm1   22s   Running   10.128.0.252   sno-v5-host1.sno-v5.ibmcloud.private   True
5a04de49-4140-45b1-906b-aa8e873eb78f
xlm-marker-1
/root/marker.bin: OK
1633 lines, largest gap 0.156722 s
```

The boot ID and the checksum are unchanged after the second move, and the log holds one boot ID. The largest gap over both moves was still 0.157 seconds, so the pause of the move back was at most that.

<!-- ev: pauses -->

The `Stopped` VM on the destination cluster stays there until clean-up.

## Troubleshooting

**The target VM stays in `WaitingForReceiver`.** A migration over a network that only half works leaves a VMIM on each cluster and a target VM that never starts. Delete both VMIMs and the target VM, as the [KubeVirt guide](https://kubevirt.io/user-guide/compute/decentralized_live_migration/) describes, fix the network, and start the migration again:

```sh
oc --kubeconfig $SRC delete vmim --all -n xlm-demo
oc --kubeconfig $DST delete vmim --all -n xlm-demo
oc --kubeconfig $DST delete vm xlm-vm1 -n xlm-demo
```

<!-- adapted from the spike log: the log names the objects to delete, not the commands. The state did not occur in either run, so these commands have not been run. -->
<!-- ev: stuck-waiting -->

**The synchronization controller stays in `ContainerCreating` with "address already in use".** The NAD has a static address. Use the whereabouts range from step 3.

**The provider cannot reach the destination cluster.** The destination security group rule for TCP 6443 from 10.243.0.0/24 is missing.

<!-- ev: br-vm-port -->
**Another way, not used here: the VM network card.** On the destination cluster an ipvlan network on the VM network card worked. On the source cluster that card is a port of the Open vSwitch bridge `br-vm`, so ipvlan needed an extra internal port. The port was removed within about 10 minutes, because the existing `br-vm` node network configuration policy re-applies its own port list. The management network interface in this page needs no host change.

## Next steps

Clean up in this order. Each command removes an object this page created.

The commands use the variables from step 2: `SRC`, `DST`, `IBMCLOUD_HOME` and the six IDs. If you start here in a new shell, set `SRC`, `DST` and `IBMCLOUD_HOME` as in Before you begin, target the resource group, and look the IDs up again:

```sh
ibmcloud target -g <resource group>
export SRC_SUBNET=$(ibmcloud is subnets --output json | jq -r --arg n "$SRC_SUBNET_NAME" '.[] | select(.name==$n) | .id')
export DST_SUBNET=$(ibmcloud is subnets --output json | jq -r --arg n "$DST_SUBNET_NAME" '.[] | select(.name==$n) | .id')
export SRC_VNI=$(ibmcloud is virtual-network-interfaces --output json | jq -r --arg n "$SRC_VNI_NAME" '.[] | select(.name==$n) | .id')
export DST_VNI=$(ibmcloud is virtual-network-interfaces --output json | jq -r --arg n "$DST_VNI_NAME" '.[] | select(.name==$n) | .id')
export SRC_SG=$(ibmcloud is security-groups --output json | jq -r --arg n "$SRC_SG_NAME" '.[] | select(.name==$n) | .id')
export DST_SG=$(ibmcloud is security-groups --output json | jq -r --arg n "$DST_SG_NAME" '.[] | select(.name==$n) | .id')
```

Delete the migrations, plans, maps, provider and secret on the source cluster, then the VM and namespace on both clusters. The DataVolume and the PVC go with the VM.

```sh
oc --kubeconfig $SRC delete migration xlm-migration xlm-migration-rev -n openshift-mtv
oc --kubeconfig $SRC delete plan xlm-plan xlm-plan-rev -n openshift-mtv
oc --kubeconfig $SRC delete networkmap xlm-netmap xlm-netmap-rev -n openshift-mtv
oc --kubeconfig $SRC delete storagemap xlm-storagemap xlm-storagemap-rev -n openshift-mtv
oc --kubeconfig $SRC delete provider sno-v5b -n openshift-mtv
oc --kubeconfig $SRC delete secret sno-v5b-provider-secret -n openshift-mtv
oc --kubeconfig $SRC delete vm xlm-vm1 -n xlm-demo
oc --kubeconfig $SRC delete namespace xlm-demo
oc --kubeconfig $DST delete namespace xlm-demo
oc --kubeconfig $DST delete clusterrolebinding sno-v5x-mig-live-migration
oc --kubeconfig $DST delete clusterrole live-migration-role
rm -f ./xlm-key ./xlm-key.pub
```

```text
migration.forklift.konveyor.io "xlm-migration" deleted from openshift-mtv namespace
migration.forklift.konveyor.io "xlm-migration-rev" deleted from openshift-mtv namespace
plan.forklift.konveyor.io "xlm-plan" deleted from openshift-mtv namespace
...
provider.forklift.konveyor.io "sno-v5b" deleted from openshift-mtv namespace
secret "sno-v5b-provider-secret" deleted from openshift-mtv namespace
virtualmachine.kubevirt.io "xlm-vm1" deleted from xlm-demo namespace
namespace "xlm-demo" deleted
namespace "xlm-demo" deleted
clusterrolebinding.rbac.authorization.k8s.io "sno-v5x-mig-live-migration" deleted
clusterrole.rbac.authorization.k8s.io "live-migration-role" deleted
```

Remove the migration network from both clusters:

```sh
for KC in $SRC $DST; do
  oc --kubeconfig $KC patch hyperconverged kubevirt-hyperconverged -n openshift-cnv --type json -p '[{"op":"remove","path":"/spec/virtualization/liveMigrationConfig/network"}]'
  oc --kubeconfig $KC delete network-attachment-definitions sno-v5x-mig-net -n openshift-cnv
done
```

Restart `virt-handler` and the synchronization controller on both clusters, so that they drop `migration0`:

```sh
for KC in $SRC $DST; do
  oc --kubeconfig $KC delete pod -n openshift-cnv -l kubevirt.io=virt-handler
  oc --kubeconfig $KC delete pod -n openshift-cnv -l kubevirt.io=virt-synchronization-controller
done
```

```text
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
networkattachmentdefinition.k8s.cni.cncf.io "sno-v5x-mig-net" deleted from openshift-cnv namespace
(same for the second cluster)
```

Remove the VPC objects: eight reserved IPs (unbind each from its VNI, then delete it) and five security group rules. The reserved IP commands take names. The rule delete command takes an ID, so each rule's ID is looked up by name first.

```sh
for N in 200 201 202 203; do
  ibmcloud is virtual-network-interface-reserved-ip-unbind $SRC_VNI sno-v5x-mig-v5-ip-$N -f
  ibmcloud is subnet-reserved-ip-delete $SRC_SUBNET sno-v5x-mig-v5-ip-$N -f
  ibmcloud is virtual-network-interface-reserved-ip-unbind $DST_VNI sno-v5x-mig-v5b-ip-$N -f
  ibmcloud is subnet-reserved-ip-delete $DST_SUBNET sno-v5x-mig-v5b-ip-$N -f
done
for R in sno-v5x-mig-sync-from-v5b sno-v5x-mig-data-from-v5b; do
  ibmcloud is security-group-rule-delete $SRC_SG $(ibmcloud is security-group-rules $SRC_SG --output json | jq -r ".[] | select(.name==\"$R\") | .id") -f
done
for R in sno-v5x-mig-sync-from-v5 sno-v5x-mig-data-from-v5 sno-v5x-mig-api-from-v5-mgmt; do
  ibmcloud is security-group-rule-delete $DST_SG $(ibmcloud is security-group-rules $DST_SG --output json | jq -r ".[] | select(.name==\"$R\") | .id") -f
done
```

```text
Reserved IP sno-v5x-mig-v5-ip-200 is disassociated with the virtual network interface.
Reserved IP sno-v5x-mig-v5-ip-200 is deleted.
...
Rule r010-f9e40ca9-... is deleted.
```

The whereabouts pool `10.243.0.0-24` in `openshift-multus` on each cluster is bookkeeping and stays. The provider `host`, the node network configuration policy `br-vm` and the namespace `vm-test` were not touched.

Where to go next:

- Read the [MTV 5.0 live migration chapter](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index#assembly_live-migration_mtv) for limits: no shareable disks, no virtio-fs devices, no LUN disks.
- Read the [MTV vSphere tutorial](../mtv-vsphere/README.md) for cold and warm migration from VMware.

## Where these come from

- [Enabling cross-cluster live migration for virtual machines, OpenShift Virtualization 4.20 (Red Hat)](https://docs.redhat.com/en/documentation/openshift_container_platform/4.20/html-single/virtualization/index#virt-enabling-cclm-for-vms)
- [Configuring the cross-cluster live migration network, OpenShift 5.0 (Red Hat)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-configuring-cross-cluster-live-migration-network)
- [Creating a long-lived service account and token for MTV providers, OpenShift 5.0 (Red Hat)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/virtualization/index#virt-creating-long-lived-account-and-token_virt-about-mtv-providers)
- [MTV 5.0 live migration chapter (Red Hat)](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html-single/planning_your_migration_to_red_hat_openshift_virtualization/index#assembly_live-migration_mtv)
- [Decentralized live migration (KubeVirt user guide)](https://kubevirt.io/user-guide/compute/decentralized_live_migration/)
- [VEP 24, cross-cluster live migration (KubeVirt enhancements)](https://github.com/kubevirt/enhancements/issues/24)
