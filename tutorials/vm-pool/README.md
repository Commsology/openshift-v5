# Run a pool of identical VMs in OpenShift Virtualization

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Create a pool of two VMs on OpenShift Virtualization 5.0, balance requests across them, scale to three and back, and watch the pool replace a deleted VM.

Time: 40 minutes

By the end of this tutorial you will have:

- a `VirtualMachinePool` of two VMs, each with its own disk and its own hostname;
- a Service in front of the pool, with requests shown reaching both VMs;
- a pool scaled to three VMs and back to two, with a scale down that removes the VM with the highest index;
- a deleted VM replaced by the pool;
- a cluster with everything this tutorial created removed.

![The golden image centos-stream9 is already on the cluster, and the root disks of the pool's VMs are cloned from it. In the namespace vm-pool-demo, the new VirtualMachinePool web creates the VMs web-0 and web-1, each with its own DataVolume, root-0 and root-1. A Service named web selects the VMs by the label pool: web. A pod named curl sends 12 requests to the Service, which spreads them across the VMs.](images/vm-pool.drawio.svg)

[Download the diagram](images/vm-pool.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The `VirtualMachinePool` `web`, which keeps two VMs running (steps 2 and 3).
2. The VMs `web-0` and `web-1`, each with its own DataVolume, cloned from the golden image (step 3).
3. The Service `web`, which selects the label `pool: web` (step 4).
4. The test pod `curl`, which sends 12 requests to the Service and counts the answers by hostname (steps 4 and 5).

## Terms used in this page

- **VirtualMachinePool**: a resource that keeps a fixed number of VMs created from one template, like a ReplicaSet for VMs. The API group is `pool.kubevirt.io`.
- **Pool VM**: a `VirtualMachine` that the pool creates and owns. It is named after the pool and an index: pool `web` makes `web-0` and `web-1`.
- **DataVolume template**: a disk definition in the VM template. The pool creates one DataVolume per VM and adds the VM's index to its name.
- **Scale in**: reduce the number of replicas. The pool chooses which VMs to stop and delete.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- A cluster that can pull `registry.access.redhat.com/ubi9/ubi-minimal`, which Step 4 uses for a test pod.
- About 90 GiB of free space in the `lvms-vg1` thin pool. Volumes are thin, so most of it stays unused.

Red Hat's OpenShift Virtualization 5.0 documentation and release notes do not mention `VirtualMachinePool`. The resource comes from upstream KubeVirt and is installed with the add-on. Red Hat states no support level for it in 5.0, so use it as an unsupported feature.

<!-- ev: support-status -->

The tutorial changes no cluster setting, and the clean-up step removes only what the steps create.

Run the commands from `tutorials/vm-pool`. Download the files for this tutorial from this page: [openshift-v5-vm-pool.tar.gz](../../openshift-v5-vm-pool.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Check that the pool resource is available

Read the API version the cluster serves for pools, and the feature gates set on the `HyperConverged` resource. The pool needs no gate.

```sh
oc get crd virtualmachinepools.pool.kubevirt.io -o jsonpath='{.spec.versions[*].name}{"\n"}'
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.featureGates}{"\n"}'
```

```text
v1alpha1 v1beta1
```

Look at the output. The first command prints `v1alpha1 v1beta1`. The second prints nothing, because no feature gate is set. This tutorial uses `v1beta1`.

<!-- ev: no-gate -->

## Step 2: Create the pool

Apply the manifest. It creates the namespace `vm-pool-demo` and a pool named `web` with two replicas. The template makes a CentOS Stream 9 VM with 1 vCPU, 2 GiB of memory and a 30 GiB root disk cloned from the `centos-stream9` golden image.

Three settings matter:

- `selector` and the label `pool: web` in the template tie the pool to its VMs. The selector must match the template labels.
- `scaleInStrategy` with `sortPolicy: DescendingOrder` makes a scale down remove the VM with the highest index. Without it the pool picks a VM at random.
- The cloud-init script runs `hostname` into a web page and starts a web server on port 8080. The guest hostname is the VM name, so each VM serves a different page. A readiness probe on port 8080 marks a VM ready only when the web server answers.

```sh
oc apply -f 01-pool.yaml
oc get vmpool web -n vm-pool-demo
```

```text
namespace/vm-pool-demo created
virtualmachinepool.pool.kubevirt.io/web created
NAME   DESIRED   CURRENT   READY   AGE
web    2                           1s
```

Look at the output. The pool exists in `vm-pool-demo` with two desired replicas.

## Step 3: Wait for the VMs and read what the pool created

Wait until both VMs are ready, then list the pool, its VMs and their DataVolumes. The VMs take a few minutes: each disk is cloned from the golden image.

```sh
oc wait vmpool/web -n vm-pool-demo --for=jsonpath='{.status.readyReplicas}'=2 --timeout=15m
oc get vmpool,vm,vmi,dv -n vm-pool-demo
```

```text
virtualmachinepool.pool.kubevirt.io/web condition met
NAME                                      DESIRED   CURRENT   READY   AGE
virtualmachinepool.pool.kubevirt.io/web   2         2         2       2m22s

NAME                               AGE     STATUS    READY
virtualmachine.kubevirt.io/web-0   2m21s   Running   True
virtualmachine.kubevirt.io/web-1   2m21s   Running   True

NAME                                       AGE     PHASE     IP            NODENAME                               READY
virtualmachineinstance.kubevirt.io/web-0   2m20s   Running   10.128.1.86   sno-v5-host1.sno-v5.ibmcloud.private   True
virtualmachineinstance.kubevirt.io/web-1   2m20s   Running   10.128.1.87   sno-v5-host1.sno-v5.ibmcloud.private   True

NAME                                PHASE       PROGRESS   RESTARTS   AGE
datavolume.cdi.kubevirt.io/root-0   Succeeded   100.0%                2m20s
datavolume.cdi.kubevirt.io/root-1   Succeeded   100.0%                2m20s
```

Look at the output. The pool shows two ready replicas. There are two VMs, `web-0` and `web-1`, and two DataVolumes, `root-0` and `root-1`: the pool added each VM's index to the template name `root`, so each VM has its own disk.

## Step 4: Put a Service in front of the pool

A pool has no Service of its own. Create a normal Service that selects the label `pool: web`. Then send 12 requests from a pod inside the cluster and count the answers by hostname.

```sh
oc apply -f 02-service.yaml
oc get endpoints web -n vm-pool-demo
oc run curl -n vm-pool-demo --rm -i --restart=Never --image=registry.access.redhat.com/ubi9/ubi-minimal -- sh -c 'for i in $(seq 1 12); do curl -s http://web; done | sort | uniq -c'
```

```text
service/web created
Warning: v1 Endpoints is deprecated in v1.33+; use discovery.k8s.io/v1 EndpointSlice
NAME   ENDPOINTS                           AGE
web    10.128.1.86:8080,10.128.1.87:8080   0s
Warning: would violate PodSecurity "restricted:latest": ...
warning: couldn't attach to pod/curl, falling back to streaming logs: unable to upgrade connection: container curl not found in pod curl_vm-pool-demo
      5 web-0
      7 web-1
pod "curl" deleted from vm-pool-demo namespace
```

Look at the output. The endpoints list has two addresses, one for each VM. The count lists `web-0` and `web-1`, each with part of the 12 requests. The Service spreads connections across the ready VMs, and the split is not exactly even. The warnings about deprecated Endpoints, PodSecurity and attaching to the pod are harmless: the requests still run and their counts still print.

## Step 5: Scale the pool to three VMs

Scale with the `scale` subresource, wait for the third VM, and send the requests again.

```sh
oc scale vmpool web -n vm-pool-demo --replicas=3
oc wait vmpool/web -n vm-pool-demo --for=jsonpath='{.status.readyReplicas}'=3 --timeout=15m
oc get vm,dv -n vm-pool-demo
oc run curl -n vm-pool-demo --rm -i --restart=Never --image=registry.access.redhat.com/ubi9/ubi-minimal -- sh -c 'for i in $(seq 1 12); do curl -s http://web; done | sort | uniq -c'
```

```text
virtualmachinepool.pool.kubevirt.io/web scaled
virtualmachinepool.pool.kubevirt.io/web condition met
NAME                               AGE     STATUS    READY
virtualmachine.kubevirt.io/web-0   4m59s   Running   True
virtualmachine.kubevirt.io/web-1   4m59s   Running   True
virtualmachine.kubevirt.io/web-2   2m11s   Running   True

NAME                                PHASE       PROGRESS   RESTARTS   AGE
datavolume.cdi.kubevirt.io/root-0   Succeeded   100.0%                4m58s
datavolume.cdi.kubevirt.io/root-1   Succeeded   100.0%                4m58s
datavolume.cdi.kubevirt.io/root-2   Succeeded   100.0%                2m11s
Warning: would violate PodSecurity "restricted:latest": ...
warning: couldn't attach to pod/curl, falling back to streaming logs: unable to upgrade connection: container curl not found in pod curl_vm-pool-demo
      3 web-0
      6 web-1
      3 web-2
pod "curl" deleted from vm-pool-demo namespace
```

Look at the output. The pool added `web-2` and the DataVolume `root-2`, and the count lists three hostnames.

## Step 6: Scale the pool back to two VMs

Scale to two. The pool stops and deletes the VM with the highest index, as the manifest set. By default the pool also deletes that VM's DataVolume.

```sh
oc scale vmpool web -n vm-pool-demo --replicas=2
for i in $(seq 1 60); do oc get vm web-2 -n vm-pool-demo >/dev/null 2>&1 || break; sleep 5; done
oc get vm,dv -n vm-pool-demo
```

```text
virtualmachinepool.pool.kubevirt.io/web scaled
NAME                               AGE     STATUS    READY
virtualmachine.kubevirt.io/web-0   5m17s   Running   True
virtualmachine.kubevirt.io/web-1   5m17s   Running   True

NAME                                PHASE       PROGRESS   RESTARTS   AGE
datavolume.cdi.kubevirt.io/root-0   Succeeded   100.0%                5m16s
datavolume.cdi.kubevirt.io/root-1   Succeeded   100.0%                5m16s
```

Look at the output. `web-2` and `root-2` are gone, and `web-0`, `web-1`, `root-0` and `root-1` remain.

## Step 7: Delete a VM and watch the pool replace it

Record the UID of `web-0`, delete the VM, and wait until a VM named `web-0` exists with a different UID. Then wait for the pool to report two ready replicas.

```sh
OLD_UID=$(oc get vm web-0 -n vm-pool-demo -o jsonpath='{.metadata.uid}')
oc delete vm web-0 -n vm-pool-demo --wait=true
for i in $(seq 1 60); do NEW_UID=$(oc get vm web-0 -n vm-pool-demo -o jsonpath='{.metadata.uid}' 2>/dev/null); [ -n "$NEW_UID" ] && [ "$NEW_UID" != "$OLD_UID" ] && break; sleep 5; done
echo "$OLD_UID $NEW_UID"
oc wait vmpool/web -n vm-pool-demo --for=jsonpath='{.status.readyReplicas}'=2 --timeout=15m
oc get vm,dv -n vm-pool-demo
```

```text
virtualmachine.kubevirt.io "web-0" deleted from vm-pool-demo namespace
0f538e88-51fe-4f36-a5a4-e79a166a4b0b 8f75519b-002c-45cd-984f-995aff4e1194
virtualmachinepool.pool.kubevirt.io/web condition met
NAME                               AGE     STATUS    READY
virtualmachine.kubevirt.io/web-0   3m29s   Running   True
virtualmachine.kubevirt.io/web-1   9m1s    Running   True

NAME                                PHASE       PROGRESS   RESTARTS   AGE
datavolume.cdi.kubevirt.io/root-0   Succeeded   100.0%     2          3m29s
datavolume.cdi.kubevirt.io/root-1   Succeeded   100.0%                9m
```

Look at the output. The two UIDs differ, so `web-0` is a new VM with the same name. The pool is back at two ready replicas. The new VM has a new copy of the disk, cloned again from the golden image.

## Clean-up

Delete the namespace with the pool, its VMs, the Service and the DataVolumes. The tutorial changed no cluster setting, so read the `HyperConverged` feature gates again and confirm that they are as in Step 1.

```sh
oc delete namespace vm-pool-demo --wait=true
unset OLD_UID NEW_UID
oc get pv | grep vm-pool-demo
oc get hyperconverged kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.featureGates}{"\n"}'
```

```text
namespace "vm-pool-demo" deleted
```

Look at the output. The `grep` finds nothing, and the feature gates are as in Step 1.

## Next steps

- Read the [upstream VirtualMachinePool guide](https://github.com/kubevirt/user-guide/blob/main/docs/user_workloads/pool.md) for the HorizontalPodAutoscaler, removing a VM from a pool, and per-VM Secrets with `nameGeneration`.
- Read the `updateStrategy` and `autohealing` fields with `oc explain virtualmachinepool.spec`. The `updateStrategy` field sets whether a template change restarts the VMs, and `maxUnavailable` limits how many are unready at once.

## Where these come from

- [Upstream VirtualMachinePool guide (KubeVirt user guide)](https://github.com/kubevirt/user-guide/blob/main/docs/user_workloads/pool.md)
