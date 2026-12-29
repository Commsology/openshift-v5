# Manage OpenShift Virtualization with the platform autopilot

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Read what the virt platform autopilot in OpenShift Virtualization 5.0 manages, remove a half-built logging stack, then turn one opt-in option on and off.

Time: 1 hour

By the end of this tutorial you will have:

- a read of the autopilot's annotations, managed objects, options and alerts;
- a check of which rights the autopilot has and which it lacks;
- a cluster with the Logging and Loki operators and the objects left by a failed `enable-logging` removed, and the Cluster Observability Operator kept;
- the `enable-kubevirt-metrics-exporter` option turned on, with the objects it created listed;
- proof that turning an option off keeps what it made, and the removal of those objects.

![The virt platform autopilot in the namespace openshift-cnv reads the annotation enable-kubevirt-metrics-exporter on the HyperConverged resource and applies the exporter in the namespace kubevirt-metrics-exporter: a daemon set with one pod, a service, a service monitor and an alert rule, and a Perses datasource and dashboard.](images/virt-autopilot.drawio.svg)

[Download the diagram](images/virt-autopilot.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The annotation `platform.kubevirt.io/enable-kubevirt-metrics-exporter` on `HyperConverged` switches the option on in step 6 and off in step 8.
2. The daemon set `kubevirt-metrics-exporter` runs one pod on the node (steps 6 and 7).
3. The service, service monitor and alert rule that belong to the exporter (step 6).
4. The Perses datasource and dashboard that the exporter adds (step 6).

## Terms used in this page

- **Virt platform autopilot**: the `virt-platform-autopilot` deployment in `openshift-cnv`. It applies opinionated settings to the virtualization platform and repairs drift. Red Hat documents three managed settings: the load-aware descheduler, observability enhancements and swap enablement ([Red Hat](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-about-platform-autopilot.adoc)).
- **Opt-in option**: an annotation on the `HyperConverged` resource, named `platform.kubevirt.io/enable-<feature>`, that switches on one more managed feature. The upstream project lists them as Technology Preview or Developer Preview ([upstream README](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/README.md)).
- **Managed-by label**: the label `platform.kubevirt.io/managed-by=virt-platform-autopilot` that the autopilot puts on the objects it applies.
- **COO**: the Cluster Observability Operator. The autopilot uses it for dashboards and console plugins.
- **ClusterLogForwarder**: the resource that tells the Red Hat OpenShift Logging operator where to send logs.
- **LokiStack**: the resource that tells the Loki Operator to run a Loki log store. It needs an S3-compatible bucket.
- **SCC**: a security context constraint, which grants a pod extra privileges on OpenShift.

## Before you begin

You need:

- `oc` logged in to the cluster as a cluster administrator.
- `python3` and `curl` on your workstation.
- Permission to delete the Logging and Loki operators. Step 5 removes them, so check that nothing else on the cluster uses them.

The tutorial does not enable logging. Logging needs an S3 bucket and, on OpenShift Virtualization 5.0.0, two workarounds that are listed in the next steps.

Options that write `MachineConfig` objects are not part of this tutorial. A `MachineConfig` change drains and reboots the node unless a node disruption policy covers the change ([Red Hat](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/machine_configuration/machine-config-node-disruption.adoc)), and a single-node cluster has no other node.

Run the commands from `tutorials/virt-autopilot`. Download the files for this tutorial from this page: [openshift-v5-virt-autopilot.tar.gz](../../openshift-v5-virt-autopilot.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Read the autopilot's state

Read the deployment, the annotations on `HyperConverged`, the objects with the managed-by label, and the alerts that are firing.

```sh
oc get deployment virt-platform-autopilot -n openshift-cnv
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.metadata.annotations}{"\n"}'
sh managed.sh
oc get clusterlogforwarders.observability.openshift.io -A -l platform.kubevirt.io/managed-by=virt-platform-autopilot -o name
sh alerts.sh
```

```text
NAME                      READY   UP-TO-DATE   AVAILABLE   AGE
virt-platform-autopilot   1/1     1            1           23h
{"kubectl.kubernetes.io/last-applied-configuration":"{...}","platform.kubevirt.io/autopilot":"true","platform.kubevirt.io/enable-logging":"false","platform.kubevirt.io/managed-by":"virt-platform-autopilot","platform.kubevirt.io/version":"1.0.0"}
machineconfig.machineconfiguration.openshift.io/90-worker-swap-online
machineconfig.machineconfiguration.openshift.io/99-openshift-machineconfig-master-psi-karg
machineconfig.machineconfiguration.openshift.io/99-openshift-machineconfig-worker-psi-karg
persesdashboard.perses.dev/autopilot-asset-health
prometheusrule.monitoring.coreos.com/virt-platform-autopilot-alerts
service/virt-platform-autopilot-metrics
serviceaccount/collector
servicemonitor.monitoring.coreos.com/virt-platform-autopilot-metrics
uiplugin.observability.openshift.io/logging
uiplugin.observability.openshift.io/monitoring
clusterlogforwarder.observability.openshift.io/instance
VirtPlatformAutopilotDependencyMissing warning Kubedescheduler 
ClusterLogForwarderNotReady error
```

Look at the output. `platform.kubevirt.io/autopilot` is `true` and `platform.kubevirt.io/version` is `1.0.0`. Without any opt-in annotation, the autopilot manages the alert rules, the metrics service, the `autopilot-asset-health` dashboard, the `monitoring` UIPlugin and `MachineConfig` objects for swap and the `psi=1` kernel argument. The list also shows two objects that a failed `enable-logging` left: the `collector` service account and the `logging` UIPlugin. `managed.sh` does not list ClusterLogForwarders, so the next command prints the ClusterLogForwarder `instance` on its own. `alerts.sh` shows `ClusterLogForwarderNotReady` and a `VirtPlatformAutopilotDependencyMissing` warning for the Kube Descheduler Operator, which is not installed.

## Step 2: List the options

The autopilot has a debug server on port 8081 inside its pod. Forward the port, read the list of features, and stop the forward. Each feature shows its opt-in annotation, or `null` when it is always on.

```sh
oc port-forward -n openshift-cnv deployment/virt-platform-autopilot 18081:8081 >/dev/null &
PF=$!
sleep 3
curl -s http://127.0.0.1:18081/debug/features | sed '/^framework:/,$d' | grep -E '^  (name|opt_in):'
kill $PF
```

```text
  name: Load-Aware Descheduler
  opt_in: null
  name: Observability Enhancements
  opt_in: null
  name: Swap Enablement
  opt_in: null
  name: In-Flight Operations
  opt_in: platform.kubevirt.io/enable-in-flight-operations=true
  name: Kubelet Performance
  opt_in: platform.kubevirt.io/enable-kubelet-performance-settings=true
  name: CPU Manager
  opt_in: kubevirtFeatureGate:CPUManager, platform.kubevirt.io/enable-cpu-manager-perf-tunings=true
  name: Incident Detection
  opt_in: platform.kubevirt.io/enable-incident-detection=true
  name: Kernel Samepage Merging (KSM) zero pages only
  opt_in: platform.kubevirt.io/enable-ksm-zero-only=true, hcoUnconfigured:spec.virtualization.ksmConfiguration
  name: KubeVirt Metrics Exporter
  opt_in: platform.kubevirt.io/enable-kubevirt-metrics-exporter=true
  name: Logging
  opt_in: platform.kubevirt.io/enable-logging=true, platform.kubevirt.io/enable-audit-logging=true
  name: MTV Operator
  opt_in: platform.kubevirt.io/enable-mtv=true
  name: MetalLB Operator
  opt_in: platform.kubevirt.io/enable-metallb=true
  name: NHC with FAR remediator and SBR detection-mode config
  opt_in: platform.kubevirt.io/enable-node-remediation=true
  name: PCI Passthrough
  opt_in: platform.kubevirt.io/openshift=true, platform.kubevirt.io/enable-pci-passthrough=true
  name: SCSI Persistent Reservations
  opt_in: platform.kubevirt.io/enable-scsi-persistent-reservations=true
  name: Transparent Huge Pages (THP) Tuning
  opt_in: platform.kubevirt.io/enable-thp-tuning=true, platform.kubevirt.io/enable-thp-tuning-kernelcore=true
  name: Troubleshooting Panel
  opt_in: platform.kubevirt.io/enable-korrel8r=true
  name: VM drain shutdown inhibitor
  opt_in: platform.kubevirt.io/enable-vm-drain-shutdown-inhibitor=true
```

Look at the output. Each `name` line is followed by its `opt_in` line. An `opt_in` line can hold two conditions separated by a comma: the Logging feature lists `enable-logging` and `enable-audit-logging`, and the CPU Manager feature also needs the KubeVirt `CPUManager` feature gate. The `sed` command drops the final `framework` block, which has its own `opt_in: null` line. Features with `opt_in: null` are on whenever `autopilot` is not `false`. The others start only when you set the annotation. The annotation `platform.kubevirt.io/autopilot=false` stops all reconciling ([upstream README](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/README.md)).

## Step 3: Check what the autopilot may do

The autopilot runs as the service account `virt-platform-autopilot`. Ask the cluster what it may do. The script `can-i.sh` runs under `bash`, so it works from zsh too. The first line is the right to bind the logging collector role, which the autopilot needs to create the collector bindings.

```sh
bash can-i.sh
```

```text
bind clusterroles/collect-application-logs                           no
create subscriptions.operators.coreos.com -n openshift-logging       no
create machineconfigurations.operator.openshift.io                   no
create machineconfigs.machineconfiguration.openshift.io              yes
create daemonsets.apps -n openshift-cnv                              yes
```
<!-- ev: rbac-gap -->

Look at the output. The autopilot may create `MachineConfig` objects and daemon sets, and may not bind the logging collector role, create subscriptions, or change the node disruption policy. The missing `bind` right is why the ClusterLogForwarder reports `ClusterRoleMissing`. The upstream project has a `bind` allowlist for the four collector roles ([upstream logging guide](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/docs/logging.md)); the 5.0.0 build does not have it. The missing subscription right matches Red Hat's statement that the autopilot does not install optional components.

## Step 4: See the leftover logging stack

List the operators, custom resources and namespaces that the failed `enable-logging` left. On a cluster where logging was never half-enabled, these commands print `the server doesn't have a resource type` or `not found` errors, and only the Cluster Observability Operator subscription is listed; skip step 5 in that case. The output in this step is from a cluster with the leftovers.

```sh
oc get subscription -A | grep -E 'cluster-logging|loki-operator|cluster-observability'
oc get clusterlogforwarder instance -n openshift-logging -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}{"\n"}{end}'
oc get uiplugin logging -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
oc get lokistack,secret -n openshift-logging
```

```text
openshift-cluster-observability-operator   cluster-observability-operator   cluster-observability-operator   redhat-operators   stable
openshift-logging                          cluster-logging                  cluster-logging                  redhat-operators   stable-6.7
openshift-operators-redhat                 loki-operator                    loki-operator                    redhat-operators   stable-6.7
observability.openshift.io/Authorized=False ClusterRoleMissing
observability.openshift.io/Valid=False ValidationFailure
Ready=False ValidationFailure
Degraded=True failed to get LokiStack logging-loki in namespace openshift-logging: lokistacks.loki.grafana.com "logging-loki" not found
Reconciled=False failed to get LokiStack logging-loki in namespace openshift-logging: lokistacks.loki.grafana.com "logging-loki" not found
Available=False 
NAME                                            TYPE                DATA   AGE
secret/cluster-logging-operator-metrics-certs   kubernetes.io/tls   2      21h
```
<!-- ev: leftover-state -->

Look at the output. Three subscriptions exist: `cluster-logging`, `loki-operator` and `cluster-observability-operator`. The ClusterLogForwarder is `Ready=False`, and the `logging` UIPlugin is `Degraded` because the LokiStack `logging-loki` does not exist. No LokiStack and no `logging-loki-storage` secret exist.

## Step 5: Remove the leftover logging stack

Use this step only on a cluster where logging was half-enabled. Every delete uses `--ignore-not-found`, and the forwarder delete runs only when its resource type exists, so a cluster without these objects passes through it, and the delete commands print nothing. Remove these, in this order:

- The ClusterLogForwarder `instance`, the `logging` UIPlugin and the `collector` service account.
- The `cluster-logging` and `loki-operator` subscriptions and their cluster service versions.
- The six custom resource definitions of the two operators.
- The namespaces `openshift-logging` and `openshift-operators-redhat`. This removes their operator groups and operator deployments.

The Cluster Observability Operator, its namespace, the `monitoring` UIPlugin and the Perses dashboards stay.

```sh
oc get crd clusterlogforwarders.observability.openshift.io >/dev/null 2>&1 && oc delete clusterlogforwarder instance -n openshift-logging --ignore-not-found
oc delete uiplugin logging --ignore-not-found
oc delete serviceaccount collector -n openshift-logging --ignore-not-found
oc delete subscription cluster-logging -n openshift-logging --ignore-not-found
oc delete csv cluster-logging.v6.7.0 -n openshift-logging --ignore-not-found
oc delete subscription loki-operator -n openshift-operators-redhat --ignore-not-found
oc delete csv loki-operator.v6.7.0 -n openshift-operators-redhat --ignore-not-found
oc wait --for=delete deployment/cluster-logging-operator -n openshift-logging --timeout=3m
oc wait --for=delete deployment/loki-operator-controller-manager -n openshift-operators-redhat --timeout=3m
oc delete crd clusterlogforwarders.observability.openshift.io logfilemetricexporters.logging.openshift.io \
  alertingrules.loki.grafana.com lokistacks.loki.grafana.com recordingrules.loki.grafana.com rulerconfigs.loki.grafana.com --ignore-not-found
oc delete namespace openshift-logging openshift-operators-redhat --wait=true --ignore-not-found
oc get csv -n openshift-cluster-observability-operator
oc get uiplugin
sh alerts.sh
```

```text
clusterlogforwarder.observability.openshift.io "instance" deleted from openshift-logging namespace
uiplugin.observability.openshift.io "logging" deleted
serviceaccount "collector" deleted from openshift-logging namespace
subscription.operators.coreos.com "cluster-logging" deleted from openshift-logging namespace
clusterserviceversion.operators.coreos.com "cluster-logging.v6.7.0" deleted from openshift-logging namespace
subscription.operators.coreos.com "loki-operator" deleted from openshift-operators-redhat namespace
clusterserviceversion.operators.coreos.com "loki-operator.v6.7.0" deleted from openshift-operators-redhat namespace
customresourcedefinition.apiextensions.k8s.io "clusterlogforwarders.observability.openshift.io" deleted
...
customresourcedefinition.apiextensions.k8s.io "rulerconfigs.loki.grafana.com" deleted
namespace "openshift-logging" deleted
namespace "openshift-operators-redhat" deleted
NAME                                    DISPLAY                          VERSION   RELEASE   REPLACES                                PHASE
cluster-observability-operator.v1.5.5   Cluster Observability Operator   1.5.5               cluster-observability-operator.v1.5.4   Succeeded
NAME         AGE
monitoring   21h
VirtPlatformAutopilotDependencyMissing warning Kubedescheduler 
ClusterLogForwarderNotReady error
```

Look at the output. The two `oc wait` commands print nothing, because the deployments were already gone. Both namespaces were deleted within 7 seconds. The Cluster Observability Operator cluster service version is in phase `Succeeded` and the `monitoring` UIPlugin remains. `ClusterLogForwarderNotReady` was still firing right after the deletes, because the alert lags; it cleared within about 4 minutes. The autopilot pod crashed and restarted while the CRDs were deleted, so `VirtPlatformAutopilotDependencyMissing` disappeared for a while and came back. Run `sh alerts.sh` again after a few minutes.

## Step 6: Turn on the metrics exporter

The `enable-kubevirt-metrics-exporter` option runs a per-node collector for VM storage latency and KVM statistics. It uses no `MachineConfig` ([upstream README](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/README.md)). Save the state in a new temporary folder first (keep the same terminal until step 9), set the annotation, wait for the daemon set, and list the new objects.

```sh
WORK=$(mktemp -d)
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.metadata.annotations}' > "$WORK/annotations-before.json"
sh managed.sh > "$WORK/managed-before.txt"
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type merge --patch-file 06-enable-exporter.yaml
until oc get daemonset kubevirt-metrics-exporter -n kubevirt-metrics-exporter >/dev/null 2>&1; do sleep 3; done
oc rollout status daemonset/kubevirt-metrics-exporter -n kubevirt-metrics-exporter --timeout=5m
sh managed.sh > "$WORK/managed-on.txt"
diff "$WORK/managed-before.txt" "$WORK/managed-on.txt"
oc get persesdashboards -n kubevirt-metrics-exporter
```

```text
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
Waiting for daemon set "kubevirt-metrics-exporter" rollout to finish: 0 of 1 updated pods are available...
daemon set "kubevirt-metrics-exporter" successfully rolled out
0a1,5
> clusterrole.rbac.authorization.k8s.io/kubevirt-metrics-exporter
> clusterrole.rbac.authorization.k8s.io/kubevirt-metrics-exporter-scc
> clusterrolebinding.rbac.authorization.k8s.io/kubevirt-metrics-exporter
> clusterrolebinding.rbac.authorization.k8s.io/kubevirt-metrics-exporter-scc
> daemonset.apps/kubevirt-metrics-exporter
3a9
> namespace/kubevirt-metrics-exporter
4a11,13
> persesdashboard.perses.dev/kubevirt-metrics-exporter
> persesdatasource.perses.dev/thanos-querier
> prometheusrule.monitoring.coreos.com/kubevirt-metrics-exporter-alerts
5a15,16
> securitycontextconstraints.security.openshift.io/kubevirt-metrics-exporter
> service/kubevirt-metrics-exporter
6a18,19
> serviceaccount/kubevirt-metrics-exporter
> servicemonitor.monitoring.coreos.com/kubevirt-metrics-exporter
NAME                        AGE
kubevirt-metrics-exporter   14s
```

Look at the output. Lines that start with `>` are the objects the option created: a namespace, a service account, two cluster roles with two cluster role bindings, an SCC, a daemon set, a service, a service monitor, an alert rule, a Perses datasource and one Perses dashboard. The daemon set runs one pod on the node. The pod started 3 seconds after the annotation was set and was ready in about 20 seconds. No `MachineConfig` was created and the node did not reboot.

## Step 7: Read the exporter's status

Check the pod, the events that the autopilot raised on `HyperConverged`, and the alerts. A `RenderFailed` or `ApplyFailed` event names an object the autopilot could not apply.

```sh
oc get pods -n kubevirt-metrics-exporter
oc get events -n openshift-cnv --field-selector involvedObject.name=kubevirt-hyperconverged,type=Warning --sort-by=.lastTimestamp | grep -v CRDMissing | tail -n 10
sh alerts.sh
```

```text
NAME                              READY   STATUS    RESTARTS   AGE
kubevirt-metrics-exporter-qwv9k   1/1     Running   0          16s
LAST SEEN   TYPE      REASON         OBJECT                                   MESSAGE
16s         Warning   ApplyFailed    hyperconverged/kubevirt-hyperconverged   Failed to apply asset kubevirt-metrics-exporter-scc-clusterrolebinding: failed to apply object: clusterrolebindings.rbac.authorization.k8s.io "kubevirt-metrics-exporter-scc" not found
44m         Warning   ReconcileHCO   hyperconverged/kubevirt-hyperconverged   Not all the operators are ready
26m         Warning   ReconcileHCO   hyperconverged/kubevirt-hyperconverged   Not all the operators are ready
```

Look at the output. The pod is `Running` and ready. An `ApplyFailed` event appeared about 30 seconds after the annotation was set: the binding `kubevirt-metrics-exporter-scc` was "not found" when the autopilot applied it. The failure was transient, and the binding existed afterwards. `alerts.sh` printed no `VirtPlatformAutopilotSyncFailed` alert. After the autopilot restart in step 5, the descheduler dependency warning does not always show.

## Step 8: Turn the exporter off

Remove the annotation with a merge patch that sets it to `null`, wait, and compare the managed objects with the list from step 6.

```sh
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type merge --patch-file 08-disable-exporter.yaml
sleep 60
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.metadata.annotations}{"\n"}'
sh managed.sh > "$WORK/managed-off.txt"
diff "$WORK/managed-on.txt" "$WORK/managed-off.txt" && echo "No object was removed"
oc get daemonset -n kubevirt-metrics-exporter
```

```text
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
{"kubectl.kubernetes.io/last-applied-configuration":"{...}","platform.kubevirt.io/autopilot":"true","platform.kubevirt.io/enable-logging":"false","platform.kubevirt.io/managed-by":"virt-platform-autopilot","platform.kubevirt.io/version":"1.0.0"}
No object was removed
NAME                        DESIRED   CURRENT   READY   UP-TO-DATE   AVAILABLE   NODE SELECTOR                     AGE
kubevirt-metrics-exporter   1         1         1       1            1           node-role.kubernetes.io/worker=   80s
```
<!-- ev: off-keeps-objects -->

Look at the output. The annotation is gone from `HyperConverged`, the message `No object was removed` appears, and the daemon set still exists. The autopilot stops managing a feature when you turn it off; it does not delete what the feature created ([upstream README](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/README.md)). The failed `enable-logging` left its objects in the same way.

## Step 9: Remove the exporter objects

Delete the namespace, which removes the daemon set, service, service monitor, alert rule, datasource and dashboard, then the five cluster-wide objects (two cluster role bindings, two cluster roles and the SCC). Compare the result with the state saved in step 6.

```sh
oc delete namespace kubevirt-metrics-exporter --wait=true
oc delete clusterrolebinding kubevirt-metrics-exporter kubevirt-metrics-exporter-scc
oc delete clusterrole kubevirt-metrics-exporter kubevirt-metrics-exporter-scc
oc delete securitycontextconstraints.security.openshift.io kubevirt-metrics-exporter
sleep 30
sh managed.sh | diff "$WORK/managed-before.txt" - && echo "Managed objects match"
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.metadata.annotations}' | diff - "$WORK/annotations-before.json" && echo "Annotations match"
sh alerts.sh
rm -r "$WORK"
unset WORK PF
```

```text
namespace "kubevirt-metrics-exporter" deleted
clusterrolebinding.rbac.authorization.k8s.io "kubevirt-metrics-exporter" deleted
clusterrolebinding.rbac.authorization.k8s.io "kubevirt-metrics-exporter-scc" deleted
clusterrole.rbac.authorization.k8s.io "kubevirt-metrics-exporter" deleted
clusterrole.rbac.authorization.k8s.io "kubevirt-metrics-exporter-scc" deleted
securitycontextconstraints.security.openshift.io "kubevirt-metrics-exporter" deleted
Managed objects match
Annotations match
VirtPlatformAutopilotDependencyMissing warning Kubedescheduler
```

Look at the output. The namespace was deleted within 12 seconds. The messages `Managed objects match` and `Annotations match` appear, which shows the cluster has the objects and annotations it had at the start of step 6. The autopilot does not recreate the deleted objects, because the annotation is gone. `alerts.sh` printed the descheduler dependency warning; it does not always show.

## Next steps

- Read [Run automated postinstallation configuration](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/post_installation_configuration/virt-platform-autopilot.adoc) in the OpenShift Virtualization 5.0 documentation source for the supported settings and the controls `disabled-resources`, `patch`, `ignore-fields` and `mode`.
- To enable logging, read the [upstream logging guide](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/docs/logging.md). It needs an S3-compatible bucket, such as an IBM Cloud Object Storage bucket, in the secret `logging-loki-storage`; a storage class for Loki's volumes; and the four collector cluster role bindings, which the 5.0.0 autopilot cannot create because it lacks the `bind` right.
- Read the option table in the [upstream README](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/README.md) for the options that change node files, such as KSM, transparent huge pages and the VM drain shutdown inhibitor.
- Read [Configure higher VM workload density](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/post_installation_configuration/virt-configuring-higher-vm-workload-density.adoc) for swap, which needs a worker pool and swap storage.

## Where these come from

- Red Hat: About the virt platform autopilot: [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-about-platform-autopilot.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-about-platform-autopilot.adoc)
- Red Hat: Run automated postinstallation configuration: [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/post_installation_configuration/virt-platform-autopilot.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/post_installation_configuration/virt-platform-autopilot.adoc)
- Red Hat: Configure higher VM workload density: [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/post_installation_configuration/virt-configuring-higher-vm-workload-density.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/post_installation_configuration/virt-configuring-higher-vm-workload-density.adoc)
- Red Hat: Node disruption policy: [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/machine_configuration/machine-config-node-disruption.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/machine_configuration/machine-config-node-disruption.adoc)
- Upstream README: [https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/README.md](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/README.md)
- Upstream logging guide: [https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/docs/logging.md](https://github.com/openshift-virtualization/virt-platform-autopilot/blob/main/docs/logging.md)
