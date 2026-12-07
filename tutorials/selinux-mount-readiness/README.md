# Find SELinux mount conflicts before OpenShift 5.1

<!-- evidence: executed where=sno-v5 date=2026-11-30 -->

Trigger the SELinuxMount readiness alert on OpenShift 5.0 with two pods that share a volume, read its metric, then clear it with seLinuxChangePolicy.

Time: 30 minutes

By the end of this tutorial you will have:

- the change that OpenShift 5.1 targets for volumes, and the alert rule that warns about it;
- two pods that share a volume with different SELinux levels, and the metric and alert that report them;
- a check of VM launcher pods for the same conflict;
- the alert cleared by setting `seLinuxChangePolicy` to `Recursive`;
- a clean-up that removes everything the tutorial created.

![Inside your cluster, the namespace selinux-demo holds pod-a and pod-b, which both use the claim shared-data. The claim is bound to the volume selinux-standin-pv, which uses the CSIDriver selinux-standin.example.com with seLinuxMount true. The kube-controller-manager reads these objects, publishes the conflict metric, and the SELinuxMountGAReadinessWorkloadsDetected alert follows.](images/selinux-mount-readiness.drawio.svg)

[Download the diagram](images/selinux-mount-readiness.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels are already there.

1. The pods `pod-a` and `pod-b` share one volume. `pod-a` has the namespace level and `pod-b` requests `s0:c100,c200`.
2. The stand-in `CSIDriver` with `seLinuxMount: true`, the `PersistentVolume` `selinux-standin-pv` and the claim `shared-data` give the pods a volume the check covers.
3. The `kube-controller-manager` reads the pods, the claim, the volume and the driver, then publishes the conflict metric (step 4).
4. The alert `SELinuxMountGAReadinessWorkloadsDetected` fires after 10 minutes of conflict (step 5).

## What changes in 5.1

In 5.0, a pod that uses a ReadWriteOnce or ReadWriteMany volume gets its SELinux label by recursive relabeling: the container runtime relabels every file on the volume when the pod starts. Red Hat targets 5.1 to mount these volumes with the `context` mount option instead, which sets the label once at mount time. Every pod that shares a volume then needs the same SELinux label and the same `seLinuxChangePolicy`, and a pod that differs "will not run and may get stuck at `ContainerCreating`" ([Red Hat runbook](https://github.com/openshift/runbooks/blob/master/alerts/cluster-storage-operator/SELinuxMountGAReadinessWorkloadsDetected.md)).

<!-- ev: change-5-1 -->

## Terms used in this page

- **SELinux label**: the `user:role:type:level` text that SELinux attaches to a process or file. Pods on OpenShift usually differ only in the `level` part, which holds the MCS categories such as `s0:c28,c17`.
- **MCS level**: the multi-category security level. OpenShift gives each namespace one level, and pods in the namespace use it.
- **seLinuxChangePolicy**: a pod setting. `MountOption` applies the label as a mount option. `Recursive` relabels every file. An empty value means `MountOption`.
- **SCC**: security context constraint. It decides which SELinux settings a pod may request.
- **CSIDriver**: the cluster object that describes a storage driver. Its `seLinuxMount` field is `true` when the driver supports the mount option.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- A node that can pull `registry.access.redhat.com/ubi9/ubi-minimal` and `quay.io/containerdisks/fedora`.

The conflict check applies only to volumes from a CSI driver whose `seLinuxMount` is `true`. A cluster whose drivers all show `false` or `<none>` in step 2 has no such driver, so Step 2 adds a stand-in driver object and a volume that uses it. The tutorial creates the namespace `selinux-demo`, the CSIDriver `selinux-standin.example.com` and the PersistentVolume `selinux-standin-pv`, and changes no existing object. Step 9 removes all three. Run the commands from `tutorials/selinux-mount-readiness`. Download the files for this tutorial from this page: [openshift-v5-selinux-mount-readiness.tar.gz](../../openshift-v5-selinux-mount-readiness.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check the alert rule and that nothing fires

The alert comes from a PrometheusRule in `openshift-cluster-storage-operator`. Read the rule, then ask Prometheus for the conflict metric and for any alert of that name.

```sh
oc -n openshift-cluster-storage-operator get prometheusrule prometheus -o json \
  | python3 -c 'import json,sys; [print(r["alert"], r["expr"], r["for"]) for g in json.load(sys.stdin)["spec"]["groups"] for r in g["rules"] if r.get("alert","").startswith("SELinuxMount")]'
./scripts/prometheus-query.sh 'selinux_warning_controller_selinux_volume_conflict'
./scripts/prometheus-query.sh 'ALERTS{alertname="SELinuxMountGAReadinessWorkloadsDetected"}'
```

```text
SELinuxMountGAReadinessWorkloadsDetected floor(sum(selinux_warning_controller_selinux_volume_conflict) / 2) > 0 10m
{"status":"success","data":{"resultType":"vector","result":[]}}
{"status":"success","data":{"resultType":"vector","result":[]}}
```

The first command prints the alert name, its expression and its `for` duration of `10m`. The two queries return an empty `result` list.

<!-- ev: step1-rule -->

## Step 2: Check which drivers support the mount option, and add a stand-in

The mount option applies only to volumes whose CSI driver sets `seLinuxMount` to `true`. Read the field for each driver on the cluster.

```sh
oc get csidriver -o custom-columns=NAME:.metadata.name,SELINUXMOUNT:.spec.seLinuxMount
```

```text
NAME         SELINUXMOUNT
topolvm.io   false
```

Look at the `SELINUXMOUNT` column. A value of `false` or `<none>` means the driver does not use the mount option. In the captured output the only driver, `topolvm.io`, shows `false`. With two pods of different SELinux levels on a volume from that driver, the conflict metric stayed empty for more than eight minutes, so the check does not cover that driver.

<!-- ev: step2-driver -->

If no driver sets `seLinuxMount` to `true`, add a stand-in. The manifest creates a CSIDriver named `selinux-standin.example.com` with `seLinuxMount: true` and a 1 GiB PersistentVolume that uses it. No node plugin serves this driver, so no pod can mount the volume. The controller that raises the conflict reads the pod, claim, volume and CSIDriver objects and does not need a working driver.

```sh
oc apply -f manifests/00-standin-driver.yaml
oc get csidriver -o custom-columns=NAME:.metadata.name,SELINUXMOUNT:.spec.seLinuxMount
```

```text
csidriver.storage.k8s.io/selinux-standin.example.com created
persistentvolume/selinux-standin-pv created
NAME                          SELINUXMOUNT
selinux-standin.example.com   true
topolvm.io                    false
```

<!-- ev: step3-standin -->

## Step 3: Create two pods that share one volume

Create the namespace and a claim for the stand-in volume. Then start `pod-a`, which takes the namespace's MCS level, and `pod-b`, which requests the level `s0:c100,c200`. `pod-b` uses a service account bound to the `privileged` SCC so that it may request a different level, and it sets `runAsUser: 1001` because the SCC the cluster picks does not assign a user ID and the image would otherwise run as root, which `runAsNonRoot` rejects.

```sh
oc apply -f manifests/01-namespace-volume.yaml
oc apply -f manifests/02-pod-a.yaml
oc apply -f manifests/03-pod-b.yaml
oc -n selinux-demo wait --for=condition=PodScheduled pod/pod-a pod/pod-b --timeout=180s
oc -n selinux-demo get pod pod-a pod-b
oc -n selinux-demo get pvc shared-data
```

```text
namespace/selinux-demo created
persistentvolumeclaim/shared-data created
pod/pod-a created
serviceaccount/pod-b created
rolebinding.rbac.authorization.k8s.io/pod-b-privileged-scc created
pod/pod-b created
pod/pod-a condition met
pod/pod-b condition met
NAME    READY   STATUS              RESTARTS   AGE
pod-a   0/1     ContainerCreating   0          72s
pod-b   0/1     ContainerCreating   0          72s
NAME          STATUS   VOLUME               CAPACITY   ACCESS MODES   STORAGECLASS      VOLUMEATTRIBUTESCLASS   AGE
shared-data   Bound    selinux-standin-pv   1Gi        RWO            selinux-standin   <unset>                 73s
```

Both pods are scheduled to the one node and stay in `ContainerCreating` because the stand-in driver cannot mount the volume.

<!-- ev: step3-pods -->

## Step 4: Read the conflict metric and the pod events

The kube-controller-manager compares the SELinux label of every pod that uses a volume and publishes one metric series for each direction of each conflicting pair.

```sh
./scripts/prometheus-query.sh 'selinux_warning_controller_selinux_volume_conflict{pod1_namespace="selinux-demo"}'
oc -n selinux-demo get events --field-selector reason=SELinuxLabelConflict
```

```text
{"status":"success","data":{"resultType":"vector","result":[{"metric":{...,"pod1_name":"pod-a","pod1_namespace":"selinux-demo","pod1_value":":::s0:c28,c27","pod2_name":"pod-b","pod2_namespace":"selinux-demo","pod2_value":":::s0:c100,c200","property":"SELinuxLabel",...},"value":[1796079349.715,"1"]},{"metric":{...,"pod1_name":"pod-b",...,"pod1_value":":::s0:c100,c200","pod2_name":"pod-a",...,"pod2_value":":::s0:c28,c27","property":"SELinuxLabel",...},"value":[1796079349.715,"1"]}]}}
LAST SEEN   TYPE     REASON                 OBJECT      MESSAGE
63s         Normal   SELinuxLabelConflict   pod/pod-a   SELinuxLabel ":::s0:c28,c27" conflicts with pod pod-b that uses the same volume as this pod with SELinuxLabel ":::s0:c100,c200". If both pods land on the same node, only one of them may access the volume.
63s         Normal   SELinuxLabelConflict   pod/pod-b   SELinuxLabel ":::s0:c100,c200" conflicts with pod pod-a that uses the same volume as this pod with SELinuxLabel ":::s0:c28,c27". If both pods land on the same node, only one of them may access the volume.
```

The `...` marks labels left out here. Look at the `property` label, which names the conflicting field, and at `pod1_name`, `pod1_value`, `pod2_name` and `pod2_value`, which name the pods and their labels. The metric value is `1`. The series appeared within one minute of the pods starting. The namespace level differs from run to run: here it was `s0:c28,c27`.

<!-- ev: step4-metric -->

## Step 5: Watch the alert go to firing

The rule has `for: 10m`, so the alert is `pending` first and `firing` after ten minutes of conflict.

```sh
./scripts/prometheus-query.sh 'ALERTS{alertname="SELinuxMountGAReadinessWorkloadsDetected"}'
```

```text
{"status":"success","data":{"resultType":"vector","result":[{"metric":{"__name__":"ALERTS","alertname":"SELinuxMountGAReadinessWorkloadsDetected","alertstate":"pending","severity":"warning"},"value":[1796079360.171,"1"]}]}}
```

Look at the `alertstate` label. It was `pending` one minute after the pods started. Run the command again until the label shows `firing`; here it did at 10.5 minutes after the pods started.

```text
{"status":"success","data":{"resultType":"vector","result":[{"metric":{"__name__":"ALERTS","alertname":"SELinuxMountGAReadinessWorkloadsDetected","alertstate":"firing","severity":"warning"},"value":[1796079917.134,"1"]}]}}
```

<!-- ev: step5-alert -->

## Step 6: Check VM launcher pods

A VM runs inside a launcher pod. Start a small VM from a container disk, wait until it is ready, then list each launcher pod's SELinux settings and the mode of each volume it uses, and query the metric for launcher pods.

```sh
oc apply -f manifests/06-vm.yaml
oc -n selinux-demo wait --for=condition=Ready vmi/selinux-vm --timeout=300s
./scripts/launcher-pods.sh
./scripts/prometheus-query.sh 'selinux_warning_controller_selinux_volume_conflict{pod1_name=~"virt-launcher-.*"} or selinux_warning_controller_selinux_volume_conflict{pod2_name=~"virt-launcher-.*"}'
```

```text
virtualmachine.kubevirt.io/selinux-vm created
virtualmachineinstance.kubevirt.io/selinux-vm condition met
selinux-demo/virt-launcher-selinux-vm-jczgn
  scc: kubevirt-controller
  pod seLinuxOptions: None  container seLinuxOptions: [None, None]
  seLinuxChangePolicy: None
{"status":"success","data":{"resultType":"vector","result":[]}}
```

The launcher pod runs under the `kubevirt-controller` SCC and has no SELinux options and no `seLinuxChangePolicy`. The script lists no volumes because this VM boots from a container disk and has no claim. The query returns no series for the launcher pod. A launcher pod that mounts a file system volume shared with a pod of another label would show a series.

<!-- ev: step6-launcher -->

## Step 7: Fix the pods with seLinuxChangePolicy

Red Hat gives three fixes: the same label on every pod, `seLinuxChangePolicy: Recursive` on every pod that uses the volume, or the namespace label `storage.openshift.io/selinux-change-policy=Recursive` for pods created later ([runbook](https://github.com/openshift/runbooks/blob/master/alerts/cluster-storage-operator/SELinuxMountGAReadinessWorkloadsDetected.md)). This step uses the second. A pod's security context cannot change while it runs, so delete both pods and create them again with the setting.

```sh
oc -n selinux-demo delete pod pod-a pod-b --wait
oc apply -f manifests/04-pod-a-fixed.yaml
oc apply -f manifests/05-pod-b-fixed.yaml
oc -n selinux-demo wait --for=condition=PodScheduled pod/pod-a pod/pod-b --timeout=180s
oc -n selinux-demo get pod pod-a pod-b -o custom-columns=NAME:.metadata.name,POLICY:.spec.securityContext.seLinuxChangePolicy
```

```text
pod "pod-a" deleted from selinux-demo namespace
pod "pod-b" deleted from selinux-demo namespace
pod/pod-a created
pod/pod-b created
pod/pod-a condition met
pod/pod-b condition met
NAME    POLICY
pod-a   Recursive
pod-b   Recursive
```

Look at the `POLICY` column. Both pods show `Recursive`. `pod-b` still requests level `s0:c100,c200`.

<!-- ev: step7-fix -->

## Step 8: Check that the metric and the alert clear

A pod with `seLinuxChangePolicy: Recursive` is not counted in conflicts, so the metric for the namespace empties. Wait one minute after Step 7, then run the queries.

```sh
./scripts/prometheus-query.sh 'selinux_warning_controller_selinux_volume_conflict{pod1_namespace="selinux-demo"}'
./scripts/prometheus-query.sh 'ALERTS{alertname="SELinuxMountGAReadinessWorkloadsDetected"}'
```

```text
{"status":"success","data":{"resultType":"vector","result":[]}}
{"status":"success","data":{"resultType":"vector","result":[]}}
```

Both queries return an empty `result` list. Here the alert had left the list 65 seconds after the pods were created again.

<!-- ev: step8-clear -->

## Step 9: Clean up

Delete the namespace. It removes the pods, the VM, the claim, the service account and the role binding. Then delete the stand-in CSIDriver and PersistentVolume.

```sh
oc delete namespace selinux-demo --wait
oc delete -f manifests/00-standin-driver.yaml
oc get namespace selinux-demo
```

```text
namespace "selinux-demo" deleted
csidriver.storage.k8s.io "selinux-standin.example.com" deleted
persistentvolume "selinux-standin-pv" deleted
Error from server (NotFound): namespaces "selinux-demo" not found
```

The last command reports that the namespace is not found.

<!-- ev: step9-cleanup -->

## Next steps

- Find every conflict on a real cluster with `selinux_warning_controller_selinux_volume_conflict > 0` before an update to 5.1.
- To opt a whole namespace out, label it `storage.openshift.io/selinux-change-policy=Recursive`. The label applies to pods created after it ([Red Hat storage documentation, section 3.8.4](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/storage/understanding-persistent-storage)).
- Read [OpenShift Virtualization storage tutorials](../storage-class-migration/README.md) for moving VM disks between storage classes.

## Where these come from

- [SELinuxMountGAReadinessWorkloadsDetected runbook (Red Hat OpenShift runbooks)](https://github.com/openshift/runbooks/blob/master/alerts/cluster-storage-operator/SELinuxMountGAReadinessWorkloadsDetected.md)
- [Understanding persistent storage (Red Hat OpenShift 5.0 docs)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/storage/understanding-persistent-storage)
