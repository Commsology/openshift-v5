# Monitor VMs with OpenShift Virtualization 5 dashboards

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Read the nine Perses dashboards in the OpenShift 5 console, trigger a VM panic alert, and follow it into the incident view and the troubleshooting panel.

Time: 40 minutes

By the end of this tutorial you will have:

- the VM inventory, utilization, top consumers, service level, time in status and node memory dashboards, opened and read in the console;
- incident detection and the troubleshooting panel, turned on and off again;
- the `VMNonRecoverableOSPanic` alert, triggered with a test VM;
- the alert, its incident and its correlated signals, found in the console;
- a cluster with everything the tutorial added removed again, and checked.

![In the namespace vm-dashboards-demo, the VM demo-web writes a file, and its metrics feed the nine Perses dashboards in the console. The VM demo-panic has an isa panic device and panics ten minutes after boot, which fires the alert VMNonRecoverableOSPanic. The Cluster Health Analyzer groups the alerts into an incident on the Incidents tab. The console links from the alert to the troubleshooting panel, which uses korrel8r.](images/vm-dashboards.drawio.svg)

[Download the diagram](images/vm-dashboards.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The VM `demo-web` writes a file so that the utilization dashboards show disk traffic (step 2).
2. The VM `demo-panic` has an `isa` panic device and crashes its own kernel ten minutes after it boots (steps 2 and 6).
3. The Cluster Health Analyzer, turned on in the `monitoring` UIPlugin, groups the panic alerts into an incident on the **Incidents** tab (steps 5 and 7).
4. The `troubleshooting-panel` UIPlugin and `korrel8r` give the alert a **Troubleshooting Panel** link (steps 5 and 8).

## Terms used in this page

- **Perses**: an open source dashboard tool. The Cluster Observability Operator runs it and shows its dashboards in the console.
- **Cluster Observability Operator (COO)**: the operator that adds observability plugins to the console, such as dashboards, incidents and the troubleshooting panel.
- **UIPlugin**: the custom resource that tells COO which console plugin to install. Its `type` field picks the plugin.
- **Incident detection**: a COO feature that groups related alerts into one incident. It runs the Cluster Health Analyzer.
- **Troubleshooting panel**: a console panel that shows signals correlated with an alert, such as related metrics, logs and events. It uses a service named Korrel8r.
- **Panic device**: a virtual device that tells the host when the guest operating system panics. The `isa` model is used here.
- **kdump**: the guest service that reboots a crashed Linux kernel after saving a memory dump.

## Before you begin

You need:

- A cluster running OpenShift 5.0 or later with OpenShift Virtualization 5.0 and the Cluster Observability Operator installed, `oc` logged in as a cluster administrator, and the web console open in a browser.
- The `centos-stream9` boot source in the `openshift-virtualization-os-images` namespace, and a default storage class.
- `jq` installed on the machine that runs `oc`.
- Room for two VMs with 1 vCPU, 2 GiB of memory and 30 GiB of disk each.

Run the commands from this folder, `tutorials/vm-dashboards`. Download the files for this tutorial from this page: [openshift-v5-vm-dashboards.tar.gz](../../openshift-v5-vm-dashboards.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check what the cluster already has

Check the dashboards, the console plugins and the alert rules. This step changes nothing.

```sh
oc get persesdashboards -A
oc get uiplugins
oc get prometheusrule -n openshift-cnv kubevirt-cnv-prometheus-rules
```

```text
NAMESPACE                                  NAME                                     AGE
openshift-cluster-observability-operator   accelerators-dashboard                   20h
openshift-cluster-observability-operator   apm-dashboard                            20h
openshift-cnv                              autopilot-asset-health                   20h
openshift-cnv                              cnv-node-memory-overview                 20h
openshift-cnv                              cnv-virtual-machines-by-time-in-status   20h
openshift-cnv                              cnv-virtual-machines-inventory           20h
openshift-cnv                              cnv-virtual-machines-service-level       20h
openshift-cnv                              cnv-virtual-machines-top-consumers       20h
openshift-cnv                              cnv-virtual-machines-utilization         20h
NAME         AGE
logging      20h
monitoring   20h
NAME                            AGE
kubevirt-cnv-prometheus-rules   22h
```

Look at the first list: nine dashboards, seven in `openshift-cnv`. The `uiplugins` list shows `monitoring`, which carries the dashboards. Incident detection and the troubleshooting panel are not on yet.

## Step 2: Start two VMs

Create the namespace `vm-dashboards-demo` and two VMs. `demo-web` writes a 200 MiB file every few seconds, so the utilization panels show disk traffic. `demo-panic` has an `isa` panic device. Ten minutes after it boots it stops `kdump` and crashes its own kernel; Step 6 uses that. Without stopping `kdump`, the guest reboots itself and reports no panic.

```sh
oc apply -f 01-vms.yaml
oc wait vm -n vm-dashboards-demo --all --for=condition=Ready --timeout=900s
```

```text
namespace/vm-dashboards-demo created
virtualmachine.kubevirt.io/demo-web created
virtualmachine.kubevirt.io/demo-panic created
virtualmachine.kubevirt.io/demo-panic condition met
virtualmachine.kubevirt.io/demo-web condition met
```

The wait ends when both VMs are `Ready`. Cloning the boot source takes a few minutes.

## Step 3: Read the inventory and utilization dashboards

Open the dashboards in the console.

1. In the console, go to **Observe** > **Dashboards (Perses)**.
2. Switch on **Show default projects**, then in the project selector choose `openshift-cnv`. The selector lists `openshift-cnv` only with that switch on.
3. Open **OpenShift Virtualization / Virtual Machines Inventory**. The page title is **Dashboards**.
4. The **Namespace** variable at the top is a multi-select. Untick **All**, then tick `vm-dashboards-demo`. The choice carries over to the other dashboards.

![The Virtual Machines Inventory dashboard in Observe > Dashboards (Perses), with the namespace variable set to vm-dashboards-demo and a table listing demo-panic and demo-web as Running](images/dashboards-inventory.png)

The inventory is one table with a row for each VM. The columns are Namespace, VM Name, Status, Instance Type, Preference, Workload, Flavor, Live Migratable, Evictable and Outdated. **OS Name** and **OS Version** are filters, not columns. The two demo VMs appear with the status `Running`.

5. Open **OpenShift Virtualization / Virtual Machines Utilization**. The namespace choice is already set.

![The Virtual Machines Utilization dashboard for vm-dashboards-demo, a table of status, guest agent, CPU, memory and storage values for demo-panic and demo-web](images/dashboards-utilization.png)

The utilization dashboard is one table with the columns Status, Guest Agent, CPU Usage, CPU Delay, Memory Usage, Memory Swap, CPU I/O Wait and Storage Traffic.

## Step 4: Read the other four VM dashboards

Open each dashboard from the same list and look at the panels.

1. **OpenShift Virtualization / Top Consumers**: memory, CPU, storage traffic, storage IOPS, network traffic and vCPU wait. Each has a top-N panel and an over-time panel. 15 seconds after `demo-web` started, the memory top-N panel showed data and the Storage Traffic panels showed **No data**, while the Utilization table already showed 18.41 MiB/s of storage traffic for `demo-web`. Wait a few minutes and reload the dashboard if a panel is empty.
2. **OpenShift Virtualization / Virtual Machines Service Level**: uptime, planned downtime and unplanned downtime, as a percentage and in hours, and a summary table.
3. **OpenShift Virtualization / Virtual Machines Time in Status**: allocated CPU, memory and disk, and a list of VMs by time in status.
4. **OpenShift Virtualization / Nodes Memory**: cluster utilization, virtual committed memory, node pressure stall information and physical memory against requests.

![The Top Consumers dashboard with the Memory section open: a top-N table listing demo-panic, demo-web and vm-test1 with their average memory use, and a memory usage over time chart](images/dashboards-top-consumers.png)

![The Nodes Memory dashboard Summary section with three gauges: Cluster Utilization, Cluster Virtual Committed and VM Virtual Committed, above a cluster utilization chart](images/dashboards-nodes-memory.png)

The same list holds **Autopilot / Asset Health**, which reports on the virt platform autopilot, and two dashboards from the Cluster Observability Operator namespace, `accelerators-dashboard` and `apm-dashboard`. Together with the six dashboards in steps 3 and 4, that is nine.

## Step 5: Turn on incident detection and the troubleshooting panel

Both features are off. Add the Cluster Health Analyzer setting to the existing `monitoring` UIPlugin, and create a second UIPlugin for the panel.

```sh
oc patch uiplugin monitoring --type merge --patch-file 02-incidents.yaml
oc apply -f 03-troubleshooting-panel.yaml
oc get uiplugins
oc get pods -A | grep -E 'health-analyzer|korrel8r'
```

```text
uiplugin.observability.openshift.io/monitoring patched
uiplugin.observability.openshift.io/troubleshooting-panel created
NAME                    AGE
logging                 20h
monitoring              20h
troubleshooting-panel   1s
openshift-cluster-observability-operator           health-analyzer-66f8d97f96-xd75w   0/1   ContainerCreating   0   1s
openshift-cluster-observability-operator           korrel8r-df6bb5c55-7rxx9           0/1   ContainerCreating   0   1s
```

The pod list shows the Cluster Health Analyzer and `korrel8r` pods once COO has created them. The console pod restarts when the panel plugin is enabled. The browser can then ask for a new login; if it does, log in again before Step 6. After this step, **Observe** > **Alerting** has an **Incidents** tab.

## Step 6: Find the panic alert

`demo-panic` panics 10 minutes after it boots. Both alerts were pending about 10.5 minutes after the VMs were `Ready`. `VMNonRecoverableOSPanic` was firing one minute later, and `ClusterVMPanicDetected` four minutes after that.

1. In the console, go to **Observe** > **Alerting**.
2. Set the project selector to **All Projects**; with a single project selected, the list shows no alerts.
3. On the **Alerts** tab, filter by name `Panic`.
4. Select `VMNonRecoverableOSPanic`.

![The Alerting page filtered by the name Panic, with the VMNonRecoverableOSPanic row expanded to show a Warning alert in the vm-dashboards-demo namespace in the Firing state](images/alerting-panic-alert.png)

The alert's labels name `vm-dashboards-demo` and `demo-panic`. `ClusterVMPanicDetected` has no `name` label, because it counts VMs across the cluster. Its description says how many panics the VM had in the last 24 hours. The same expression can be run in **Observe** > **Metrics** with `kubevirt_vmi_guest_os_panic_total`.

<!-- ev: panic-alert -->

## Step 7: Read the incident

1. Go to **Observe** > **Alerting** and select the **Incidents** tab.
2. Find the incident that holds the panic alert. It appeared about 5 minutes after the alerts fired.

![The Incidents tab with one kubevirt incident expanded to list ClusterVMPanicDetected and VMNonRecoverableOSPanic, both Warning and firing, above an alerts timeline](images/incidents-panic.png)

An incident groups alerts that the Cluster Health Analyzer judges to be related. It appears only after the alerts fire. Both panic alerts were in one group, with component `kubevirt` and layer `workload`.

## Step 8: Open the troubleshooting panel

1. Go to **Observe** > **Alerting** and select `VMNonRecoverableOSPanic`.
2. Select the **Troubleshooting Panel** link next to the chart.

![The Troubleshooting panel open beside the VMNonRecoverableOSPanic alert details, showing a graph from the alert to the related VirtualMachine, VirtualMachineInstance, Pod, DataVolume, PersistentVolumeClaim, Node, Event and Metric items with counts](images/troubleshooting-panel.png)

The link appears only when Korrel8r finds correlated items for the alert. The panel shows a graph from the alert to the related VirtualMachine, VirtualMachineInstance, Pod, DataVolume, PersistentVolumeClaim, Node, Event and Metric items, with a count on each.

## Clean-up

Delete the VMs, the panel UIPlugin and the Cluster Health Analyzer setting. Then check that the cluster matches Step 1.

```sh
oc delete -f 01-vms.yaml
oc delete uiplugin troubleshooting-panel
oc patch uiplugin monitoring --type json --patch '[{"op":"remove","path":"/spec/monitoring/clusterHealthAnalyzer"}]'
oc get uiplugins
oc get uiplugin monitoring -o jsonpath='{.spec}{"\n"}'
oc get ns vm-dashboards-demo
oc get pods -A | grep -E 'health-analyzer|korrel8r'
```

```text
namespace "vm-dashboards-demo" deleted
virtualmachine.kubevirt.io "demo-web" deleted from vm-dashboards-demo namespace
virtualmachine.kubevirt.io "demo-panic" deleted from vm-dashboards-demo namespace
uiplugin.observability.openshift.io "troubleshooting-panel" deleted
uiplugin.observability.openshift.io/monitoring patched
NAME         AGE
logging      21h
monitoring   21h
{"monitoring":{"perses":{"enabled":true}},"type":"Monitoring"}
Error from server (NotFound): namespaces "vm-dashboards-demo" not found
```

The `monitoring` spec shows only `perses` with `enabled: true`. The namespace is gone, and the pod search finds nothing.

Deleting the panel UIPlugin removes its `ConsolePlugin` object but leaves its name in the console operator's plugin list. Remove the name, then check that it is gone:

```sh
oc patch console.operator cluster --type merge -p "{\"spec\":{\"plugins\":$(oc get console.operator cluster -o json | jq -c '.spec.plugins - ["troubleshooting-panel-console-plugin"]')}}"
oc get console.operator cluster -o jsonpath='{.spec.plugins}{"\n"}'
```

```text
console.operator.openshift.io/cluster patched
["networking-console-plugin","monitoring-plugin","kubevirt-plugin","nmstate-console-plugin","forklift-console-plugin","monitoring-console-plugin","cluster-update-console-plugin"]
```

The plugin list holds no `troubleshooting-panel-console-plugin`. The panic alerts stay in the alert history for 24 hours after the VM is deleted.

## Next steps

- Read the alert runbook: [VMNonRecoverableOSPanic](https://github.com/openshift/runbooks/blob/master/alerts/openshift-virtualization-operator/VMNonRecoverableOSPanic.md).
- Read the COO guide to [UI plugins](https://github.com/rhobs/observability-operator/blob/main/docs/user-guides/observability-ui-plugins.md).

## Where these come from

- Observability operator: UI plugins guide: [https://github.com/rhobs/observability-operator/blob/main/docs/user-guides/observability-ui-plugins.md](https://github.com/rhobs/observability-operator/blob/main/docs/user-guides/observability-ui-plugins.md)
- OpenShift runbook: VMNonRecoverableOSPanic: [https://github.com/openshift/runbooks/blob/master/alerts/openshift-virtualization-operator/VMNonRecoverableOSPanic.md](https://github.com/openshift/runbooks/blob/master/alerts/openshift-virtualization-operator/VMNonRecoverableOSPanic.md)
- Red Hat: OpenShift Virtualization 5.0 release notes: [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/release_notes/virt-5-0-release-notes.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/release_notes/virt-5-0-release-notes.adoc)
