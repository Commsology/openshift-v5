# Update an OpenShift 4.22 cluster to 5.0 in place

<!-- evidence: executed where=sno-v422 date=2026-11-14 -->

Check a single-node OpenShift 4.22 cluster against Red Hat's update gates, back up etcd, update it to 5.0.1 on the fast-5.0 channel and verify the result.

Time: 90 minutes

By the end of this tutorial you will have:

- a read of the update gates of a 4.22 cluster: the `Upgradeable` condition, the administrator acknowledgement gates and the update risks that the update service lists, as [Red Hat describes them](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/updating_clusters/preparing-to-update-a-cluster);
- a check of the container runtime, the removed APIs in use and the HAProxy version setting before the update;
- an etcd backup of a single-node cluster;
- a cluster on the `fast-5.0` channel that you updated to 5.0.1 and followed with `oc adm upgrade status`;
- a list of what the update changed (the version, the Ingress Controller's HAProxy version, the default catalogs) and what it left alone (the node operating system).

![A single-node OpenShift cluster going from 4.22.22 to 5.0.1. The Red Hat update service on the fast-5.0 channel offers 5.0.1 to the Cluster Version Operator in the cluster. The operator restarts the node, which runs RHCOS 9.8 with crun. An etcd backup is taken on the node first. The Ingress Controller moves from HAProxy 2.8 to 3.2 and the default catalogs move from the v4.22 tag to the v5.0 tag.](images/inplace-update.drawio.svg)

[Download the diagram](images/inplace-update.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The cluster follows the `fast-5.0` channel of the Red Hat update service, which offers 5.0.1 (step 7).
2. The etcd backup is taken on the node before the update, in `/home/core/assets/backup` (step 6).
3. The Cluster Version Operator applies the 5.0.1 release and the node restarts (step 8).
4. The Ingress Controller changes from HAProxy 2.8 to HAProxy 3.2 because `spec.haproxyVersion` is empty (steps 4 and 9).
5. The default catalogs change from the `v4.22` image tag to the `v5.0` tag (steps 5 and 9).

## Terms used in this page

- **In-place update**: an update of the running cluster to a new minor version by the Cluster Version Operator. It needs no new cluster and no data migration. [Red Hat: Updating a cluster to 5.0](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/updating_clusters/performing-a-cluster-update)
- **Cluster Version Operator (CVO)**: the operator that downloads the release image, applies it and reports progress in the `ClusterVersion` resource.
- **Update channel**: the stream of update recommendations that the cluster follows, such as `fast-5.0`. The channel decides which target versions the cluster is offered.
- **Gate**: a condition that stops a minor version update until it is cleared. An operator reports `Upgradeable=False`, or an administrator acknowledgement is missing.
- **Conditional update**: a target version that the update service lists with a known risk. The CVO checks whether the risk applies to the cluster.
- **crun and runC**: the two OCI container runtimes that CRI-O can use. 5.0 deprecates runC.
- **HAProxy version**: the version of the HAProxy proxy in the default Ingress Controller. 4.22 runs HAProxy 2.8. 5.0 runs HAProxy 3.2 by default.
- **RHCOS**: Red Hat Enterprise Linux CoreOS, the node operating system. A 4.22 cluster runs RHCOS 9.

## Before you begin

You need:

- A single-node OpenShift 4.22 cluster at a version from 4.22.17 to 4.22.22, with no workloads that you cannot lose. The `fast-5.0` channel offers 5.0.1 from 4.22.17 to 4.22.22. The update to 5.0.1 restarts the node, so the API and every workload stop for the restart.
- `oc` 4.22 or later and `jq` on your workstation. Point `KUBECONFIG` at the kubeconfig file for the cluster.
- The cluster nodes can reach `quay.io`, `registry.redhat.io` and `api.openshift.com`, or your mirror registry. The update downloads about 1.5 GB of images to the node.
- No existing `openshift-storage` namespace. Step 5 creates it and the clean-up deletes it.
- At least 20 GB free on the node's root file system for the update and the etcd backup.
- The files for this tutorial, in the folder `tutorials/inplace-update`. Download them from this page as [openshift-v5-inplace-update.tar.gz](../../openshift-v5-inplace-update.tar.gz), unpack it, and run the commands from the folder it makes.

The tutorial creates one backup directory on the node. It changes the channel of the cluster and starts the update, and Red Hat does not support a rollback. Run it first on a cluster that you can rebuild.

Set the variable, then run every command from the folder of this tutorial.

```sh
export KUBECONFIG=<path to the kubeconfig file of the 4.22 cluster>
```

## Step 1: Check the version, the nodes and the operators

An update starts only from a healthy cluster. Read the version, the node, every cluster Operator that is not healthy and the machine config pools. The `awk` filter prints a cluster Operator only when it is not `Available=True`, `Progressing=False` and `Degraded=False`.

```sh
oc version
oc get nodes -o wide
oc get co --no-headers | awk '$3 != "True" || $4 != "False" || $5 != "False"'
oc get mcp
```

```text
Client Version: 5.0.1
Kustomize Version: v5.8.1
Server Version: 4.22.22
Kubernetes Version: v1.35.9
NAME                                       STATUS   ROLES                         AGE   VERSION   INTERNAL-IP     EXTERNAL-IP   OS-IMAGE                                                KERNEL-VERSION                 CONTAINER-RUNTIME
sno-v422-host1.sno-v422.ibmcloud.private   Ready    control-plane,master,worker   31m   v1.35.9   10.243.128.20   <none>        Red Hat Enterprise Linux CoreOS 9.8.20261103-0 (Plow)   5.14.0-687.65.1.el9_8.x86_64   cri-o://1.35.10-4.rhaos4.22.git9943eab.el9
NAME     CONFIG                                             UPDATED   UPDATING   DEGRADED   MACHINECOUNT   READYMACHINECOUNT   UPDATEDMACHINECOUNT   DEGRADEDMACHINECOUNT   AGE
master   rendered-master-aa5a9c1753f70093c527a119a258a812   True      False      False      1              1                   1                     0                      28m
worker   rendered-worker-aa628790aed8f87e2371812d1a722aea   True      False      False      0              0                   0                     0                      28m
```

The server is 4.22.22 on one node that has all three roles, and the node is `Ready`. The `awk` command prints nothing, so every cluster Operator is available, not progressing and not degraded. Both machine config pools are `UPDATED True`.
<!-- ev: healthy-before -->

## Step 2: Read the update gates

A minor version update does not start while a gate is closed. Two things close a gate: an Operator that reports `Upgradeable=False`, and an administrator acknowledgement that Red Hat requires for the target release. Read both.

```sh
oc get clusterversion version -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
oc get configmap admin-gates -n openshift-config-managed -o json | jq '.data // "no gates"'
oc get configmap admin-acks -n openshift-config -o json | jq '.data // "no acknowledgements"'
```

```text
RetrievedUpdates=True
ImplicitlyEnabledCapabilities=False
ReleaseAccepted=True
Available=True
Failing=False
Progressing=False
"no gates"
"no acknowledgements"
```

Look at the condition list. The list has no `Upgradeable` condition. The `admin-gates` config map holds the acknowledgements that the running release asks for, and 4.22.22 asks for none, so no acknowledgement is needed before the update to 5.0.1. The description of the `admin-gates` config map says that the administrator records an acknowledgement for each gate in the `admin-acks` config map in `openshift-config`.
<!-- ev: gates-closed-none -->

## Step 3: Check the container runtime

5.0 deprecates the runC container runtime. The 5.0 release notes state that a cluster that uses runC cannot move its nodes to RHCOS 10.2. The 4.22 to 5.0 update itself does not change the runtime. Check which runtime the node uses and that no `ContainerRuntimeConfig` changes it.

```sh
oc get containerruntimeconfig
NODE=$(oc get nodes -o jsonpath='{.items[0].metadata.name}')
oc debug node/$NODE -q -- chroot /host grep -r "^default_runtime" /etc/crio/
```

```text
No resources found
/etc/crio/crio.conf.d/00-default:default_runtime = "crun"
```

No `ContainerRuntimeConfig` exists, and CRI-O on the node uses `crun`. The release notes state that a cluster on runC must be configured to use `crun` before any move to RHCOS 10.2.
<!-- ev: runtime-crun -->

## Step 4: Check for removed APIs and the HAProxy setting

The API server counts every request to a deprecated API. A removed API shows a non-empty `removed_release` label. The default Ingress Controller also changes HAProxy version at this update, from 2.8 to 3.2, unless `spec.haproxyVersion` pins 2.8. Check both.

```sh
oc get --raw /metrics | grep '^apiserver_requested_deprecated_apis' | grep -v 'removed_release=""'
oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.spec.haproxyVersion}{"|\n"}'
oc exec -n openshift-ingress deploy/router-default -- haproxy -v | head -1
```

```text
|
HAProxy version 2.8.18-ae90be6 2025/12/25 - https://haproxy.org/
```

The first command prints nothing, so no request to an API that a later release removes was counted. The `haproxyVersion` field is empty, so the Ingress Controller follows the release default, and it runs HAProxy 2.8.18 now. After the update it runs HAProxy 3.2. To keep HAProxy 2.8 through the update, run `oc patch ingresscontroller default -n openshift-ingress-operator --type=merge -p '{"spec":{"haproxyVersion":"2.8"}}'` now. The tutorial leaves the field empty. Red Hat lists the HAProxy 3.2 behaviour changes in the [5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes).
<!-- ev: removed-apis-none -->
<!-- ev: haproxy-before -->

## Step 5: Check installed Operators and their catalogs

The default catalogs switch from the `v4.22` image tag to the `v5.0` tag during the update. An Operator installed with Operator Lifecycle Manager needs a version that the 5.0 catalog still serves. The tutorial uses LVM Storage as the example Operator. Install it from `manifests/01-operator.yaml`, wait for it to succeed, then list the Operators, the subscriptions and the catalog images.

```sh
oc apply -f manifests/01-operator.yaml
oc get csv -A --no-headers -o custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,PHASE:.status.phase
oc get subscription -A -o custom-columns=NAMESPACE:.metadata.namespace,NAME:.metadata.name,CHANNEL:.spec.channel,SOURCE:.spec.source
oc get catalogsource -n openshift-marketplace -o custom-columns=NAME:.metadata.name,IMAGE:.spec.image
```

```text
namespace/openshift-storage created
operatorgroup.operators.coreos.com/lvms-operator-group created
subscription.operators.coreos.com/lvms-operator created
openshift-operator-lifecycle-manager   packageserver           Succeeded
openshift-storage                      lvms-operator.v4.22.0   Succeeded
NAMESPACE           NAME            CHANNEL       SOURCE
openshift-storage   lvms-operator   stable-4.22   redhat-operators
NAME                  IMAGE
certified-operators   registry.redhat.io/redhat/certified-operator-index:v4.22
community-operators   registry.redhat.io/redhat/community-operator-index:v4.22
redhat-operators      registry.redhat.io/redhat/redhat-operator-index:v4.22
```

The Operator `lvms-operator.v4.22.0` is `Succeeded` on the `stable-4.22` channel, and all three catalogs use the `v4.22` tag. Run the `oc get csv` command again if the Operator is not yet listed, because the install takes about a minute. Operators installed from `redhat-operators`, `certified-operators` or `community-operators` need a channel that the `v5.0` catalog serves. Check each one in the console under **Ecosystem**, **Installed Operators**, or read its channels with `oc get packagemanifest <name> -n openshift-marketplace`. The packages in the 5.0 catalog are visible only after the update.
<!-- ev: operators-before -->

## Step 6: Back up etcd

Red Hat does not support an update rollback, and does not officially support restoring a single-node cluster from an etcd backup. The backup is the only copy of the cluster state if the update fails, so take it first. The `cluster-backup.sh` script on the node saves an etcd snapshot and the static pod resources into one directory on the node's disk. Check the free space, run the script through a debug pod on the node and list the result.

```sh
oc debug node/$NODE -q -- chroot /host df -h /var
oc debug node/$NODE -q -- chroot /host /usr/local/bin/cluster-backup.sh /home/core/assets/backup
oc debug node/$NODE -q -- chroot /host ls -lh /home/core/assets/backup
```

```text
Filesystem      Size  Used Avail Use% Mounted on
/dev/vda4       250G   28G  222G  12% /var
...
Snapshot saved at /home/core/assets/backup/snapshot_2026-11-14_001301.db
Server version 3.6.0
{"hash":629327819,"revision":18940,"totalKey":7799,"totalSize":61231104,"version":"3.6.0"}
snapshot db and kube resources are successfully saved to /home/core/assets/backup
total 59M
-rw-------. 1 root root 59M Nov 14 00:13 snapshot_2026-11-14_001301.db
-rw-------. 1 root root 72K Nov 14 00:13 static_kuberesources_2026-11-14_001301.tar.gz
```

The backup directory holds a 59 MB snapshot and a 72 KB archive of the static pod resources. The `...` line stands for the script's progress lines. Copy both files off the node before you start the update, because a node that does not restart cannot be read. The tutorial leaves them on the node and step 9 removes them.
<!-- ev: etcd-backup -->

## Step 7: Choose the channel and start the update

The update service offers 5.0 versions only on the channel that matches the target minor version. Switch the channel, then list the update options and their risks, as [Red Hat describes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/updating_clusters/performing-a-cluster-update). The recommendation check needs a login that has a token. The kubeconfig file that the installer writes uses a client certificate, and with it `oc adm upgrade recommend` prints `Failed to check for at least some preconditions: no token is currently in use for this session`. Run `oc login` as a cluster administrator first, with `KUBECONFIG` pointing at a separate file for the session.

```sh
oc adm upgrade channel fast-5.0
oc adm upgrade recommend
oc adm upgrade --to=5.0.1
```

```text
The following conditions found no cause for concern in updating this cluster to later releases: recommended/CriticalAlerts (AsExpected), recommended/NodeAlerts (AsExpected), recommended/PodDisruptionBudgetAlerts (AsExpected), recommended/PodImagePullAlerts (AsExpected), recommended/UpdatePrecheckAlerts (AsExpected)

Upstream update service is unset, so the cluster will use an appropriate default.
Channel: fast-5.0 (available channels: candidate-4.22, candidate-4.23, candidate-5.0, eus-4.22, fast-4.22, fast-5.0, stable-4.22)

Updates to 5.0:
  VERSION     ISSUES
  5.0.1       no known issues relevant to this cluster

Requested update to 5.0.1
```

Look at the `ISSUES` column. `no known issues relevant to this cluster` means the update service lists no conditional risk for this cluster. On `stable-4.22` the same command listed no update, because the 4.22 to 5.0 edge was published only on `fast-5.0` and `candidate-5.0`. After the request, the CVO needs about a minute to start, and `oc adm upgrade status` first prints `The cluster is not updating.`
<!-- ev: channel-edge -->

## Step 8: Follow the update

The CVO applies the new release image Operator by Operator. `oc adm upgrade status` shows the current stage, and `oc get clusterversion` shows the progress counter. Run both every minute or two.

```sh
oc adm upgrade status
oc get clusterversion version
```

```text
= Control Plane =
Assessment:      Progressing
Target Version:  5.0.1 (from 4.22.22)
Completion:      3% (1 operators updated, 0 updating, 33 waiting)
Duration:        32s (Est. Time Remaining: 1h11m)
Operator Health: 34 Healthy

Control Plane Nodes
NAME                                       ASSESSMENT   PHASE     VERSION   EST   MESSAGE
sno-v422-host1.sno-v422.ibmcloud.private   Outdated     Pending   4.22.22   ?     

= Update Health =
SINCE   LEVEL   IMPACT   MESSAGE
32s     Info    None     Update is proceeding well
```

The API server was unreachable twice during the update on the single node, and every `oc` command failed while it was down:

- **About 8 minutes at the start.** The control plane static pods (`etcd`, `kube-apiserver`, `kube-controller-manager`, `kube-scheduler`) are replaced one at a time. The `oc` errors in this window were `Client.Timeout exceeded`, then `Unauthorized`, then `connection refused`, then `Unauthorized` again, and the last one cleared when the authentication Operator was running again.
- **About 9 minutes near the end.** The Machine Config Operator applies the new operating system image and restarts the node.

`oc adm upgrade status` shows `Update Stalled` with `MultipleErrors` while Operators restart after the node comes back. The state cleared on its own within about 5 minutes. The status also showed `Alert is firing: CSV failed for over 2 minutes` near the end, from the LVM Storage Operator restarting, and the alert cleared when the node was back. Wait until `oc get clusterversion version` shows `5.0.1` with `PROGRESSING False`. The counter `Working towards 5.0.1: 922 of 1063 done` fell back to `703 of 1063` once, because the CVO restarted on the new release and counted again.

```text
version   5.0.1     True        False         27s     Cluster version is 5.0.1
```

<!-- ev: update-duration -->
The update history shows the start at 00:15:50 and the finish at 01:13:11 on the same day, a duration of 57 minutes 21 seconds on a node with 8 vCPUs and 40 GB of memory.

## Step 9: Verify the 5.0.1 cluster and clean up

Read what the update changed and what it left alone, then remove what the tutorial created.

```sh
oc get nodes -o wide
oc get co --no-headers | awk '$2 != "5.0.1" || $3 != "True" || $4 != "False" || $5 != "False"'
oc get mcp
oc debug node/$NODE -q -- chroot /host grep -r "^default_runtime" /etc/crio/
oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.spec.haproxyVersion}{"|"}{.status.effectiveHAProxyVersion}{"\n"}'
oc exec -n openshift-ingress deploy/router-default -- haproxy -v | head -1
oc get catalogsource -n openshift-marketplace -o custom-columns=NAME:.metadata.name,IMAGE:.spec.image
oc get packagemanifest lvms-operator -n openshift-marketplace -o jsonpath='{range .status.channels[*]}{.name}{" "}{.currentCSV}{"\n"}{end}'
```

```text
NAME                                       STATUS   ROLES                         AGE   VERSION   INTERNAL-IP     EXTERNAL-IP   OS-IMAGE                                                KERNEL-VERSION                         CONTAINER-RUNTIME
sno-v422-host1.sno-v422.ibmcloud.private   Ready    control-plane,master,worker   94m   v1.36.5   10.243.128.20   <none>        Red Hat Enterprise Linux CoreOS 9.8.20261102-0 (Plow)   5.14.0-687.65.1.el9_8.x86_64 (amd64)   cri-o://1.36.7-202610292257.p2.g9186725.assembly.stream.el9
NAME     CONFIG                                             UPDATED   UPDATING   DEGRADED   MACHINECOUNT   READYMACHINECOUNT   UPDATEDMACHINECOUNT   DEGRADEDMACHINECOUNT   AGE
master   rendered-master-4f821cace464898c02437f91d209cd33   True      False      False      1              1                   1                     0                      91m
worker   rendered-worker-5b628b3a6703e3c622a23ef55f8d4b07   True      False      False      0              0                   0                     0                      91m
/etc/crio/crio.conf.d/00-default:default_runtime = "crun"
|3.2
HAProxy version 3.2.22-1e52168e9 2026-07-29 - https://haproxy.org/
NAME                  IMAGE
certified-operators   registry.redhat.io/redhat/certified-operator-index:v5.0
community-operators   registry.redhat.io/redhat/community-operator-index:v5.0
redhat-operators      registry.redhat.io/redhat/redhat-operator-index:v5.0
stable-4.22 lvms-operator.v4.22.0
stable-5.0 lvms-operator.v5.0.0
```

Look at each result:

- **Version.** The node runs Kubernetes 1.36.5 and CRI-O 1.36.7. The `awk` filter prints nothing, so every cluster Operator is at 5.0.1 and healthy, and both machine config pools are `UPDATED True`.
- **Operating system.** The node still runs RHCOS 9.8. The update to 5.0.1 does not move the node to RHCOS 10.2. That is a separate step.
- **Container runtime.** The default runtime is still `crun`.
- **HAProxy.** `spec.haproxyVersion` is empty and `status.effectiveHAProxyVersion` is `3.2`. The router runs HAProxy 3.2.22. The field is named `effectiveHAProxyVersion` in 5.0 and does not exist in 4.22 status.
- **Catalogs.** All three catalogs now use the `v5.0` tag. The LVM Storage Operator stayed on `stable-4.22` at `lvms-operator.v4.22.0` and kept running. The 5.0 catalog also serves `stable-5.0`.
<!-- ev: after-update -->

The Operator does not change channel on its own. Move it to the 5.0 channel, wait for the new version, then set the cluster channel to `stable-5.0` so that later updates follow the stable stream.

```sh
oc patch subscription lvms-operator -n openshift-storage --type=merge -p '{"spec":{"channel":"stable-5.0"}}'
oc get csv -n openshift-storage
oc adm upgrade channel stable-5.0
```

```text
subscription.operators.coreos.com/lvms-operator patched
NAME                   DISPLAY       VERSION   RELEASE   REPLACES                PHASE
lvms-operator.v5.0.0   LVM Storage   5.0.0               lvms-operator.v4.22.0   Succeeded
```

The new version `lvms-operator.v5.0.0` replaces `v4.22.0` and reaches `Succeeded`. The second command can print only the table header at first. Run it again after a few seconds.
<!-- ev: operator-channel -->

Remove the example Operator and the etcd backup. Delete the CSV first, because deleting the subscription does not remove it. Then delete the backup directory on the node.

```sh
oc delete csv lvms-operator.v5.0.0 -n openshift-storage
oc delete -f manifests/01-operator.yaml
oc debug node/$NODE -q -- chroot /host rm -rf /home/core/assets/backup
```

```text
clusterserviceversion.operators.coreos.com "lvms-operator.v5.0.0" deleted from openshift-storage namespace
namespace "openshift-storage" deleted
operatorgroup.operators.coreos.com "lvms-operator-group" deleted from openshift-storage namespace
subscription.operators.coreos.com "lvms-operator" deleted from openshift-storage namespace
```

The namespace `openshift-storage` is gone and only the `packageserver` ClusterServiceVersion remains. The cluster stays on 5.0.1 and on the channel `stable-5.0`, because the update cannot be undone.

## Next steps

- Read the [Operator Update Planner](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes) entry in the release notes: the 5.0 console shows the support phase and compatibility of OLM Classic Operators on the **Installed Operators** page.
- Move the nodes from RHCOS 9 to RHCOS 10 with [Check RHEL CoreOS 10 changes on OpenShift 5 nodes](../rhcos-10/README.md).

## Where these come from

- Red Hat: Preparing to update a cluster: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/updating_clusters/preparing-to-update-a-cluster](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/updating_clusters/preparing-to-update-a-cluster)
- Red Hat: Updating a cluster to 5.0: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/updating_clusters/performing-a-cluster-update](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/updating_clusters/performing-a-cluster-update)
- Red Hat: OpenShift 5.0 release notes: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes)
