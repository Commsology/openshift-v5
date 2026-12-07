# Check what Hyper-V disk pre-copy does in MTV 5.0

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Run an MTV 5.0 Hyper-V plan with preCopySourceDisks and see what it changes. It does not copy while the source VM runs, and it did not shorten downtime.

Time: 30 minutes

**In MTV 5.0.0 (Developer Preview), `preCopySourceDisks` does not copy the disks while the source VM runs.** <!-- ev: dev-preview-status --> The plan powers the VM off first (the pipeline steps `StorePowerState`, `PowerOffSource` and `WaitForPowerOff`). <!-- ev: off-before-copy --> Then an init container converts the VHDX file to a raw block PVC, and virt-v2v customises the guest. <!-- ev: init-container-copy --> On the same host and guest, the source VM was off for 3 minutes 29 seconds with the field set and 2 minutes 42 seconds without it, so the field added about 47 seconds. <!-- ev: slower-than-cold --> What the field changes is where the disk lands: as a raw block PVC, written by an init container before conversion.

This page builds on [Build a Hyper-V host on IBM Cloud VPC as a migration source](../mtv-hyperv/host.md) and [Migrate a Hyper-V VM to OpenShift Virtualization with MTV](../mtv-hyperv/README.md).

By the end of this tutorial you will have:

- an account of what `preCopySourceDisks` does, and that it is a Developer Preview field
- a Hyper-V plan that sets the field
- the two phases of the disk transfer, read from the conversion pod
- the source VM off time and the total time compared with a cold migration, and the result that the field does not reduce downtime in MTV 5.0.0
- a clean-up that removes every object the page created, and the Hyper-V host

![Top to bottom: the Hyper-V host with the VM ubuntu-src and its SMB share; the namespace openshift-mtv with the plan hv-precopy and the provider hyperv-source; and the namespace mtv-hv-precopy. The plan powers off the source VM. An init container reads the VHDX file over SMB and writes raw data to a block PVC, then virt-v2v changes the guest in place, and the VM boots from the PVC.](images/mtv-hyperv-precopy.drawio.svg)

[Download the diagram](images/mtv-hyperv-precopy.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels were already there.

1. The plan `hv-precopy` with `preCopySourceDisks: true` and its maps `hv-precopy-netmap` and `hv-precopy-storagemap` (step 2).
2. Phase 1, the init container `hyperv-disk-copy`, which converts the VHDX file to raw data (step 3).
3. Phase 2, virt-v2v, which changes the guest in place on the same device (step 3).
4. The raw block PVC in the namespace `mtv-hv-precopy` (steps 3 and 5).
5. The migrated VM `ubuntu-src` (step 5).

## Terms used in this page

- **preCopySourceDisks**: a boolean field of the MTV `Plan` resource, in `spec`. When `true`, the disks of a Hyper-V VM go through two phases.
- **Phase 1**: an init container named `hyperv-disk-copy` in the conversion pod. It runs `qemu-img convert` to turn each VHDX file on the SMB share into raw data on the target block device.
- **Phase 2**: virt-v2v changes the guest in place on that device, for example to add drivers. It does not copy the disk again.
- **Developer Preview**: a Red Hat support level. Red Hat does not support the feature, and it can change or be removed.
- **Source-off time**: the time from when the plan turns the source VM off to when the VM on OpenShift is running.

## Before you begin

You need:

- The Hyper-V host from part 1 of the earlier tutorial, built with steps 1 to 6 of [Build a Hyper-V host on IBM Cloud VPC as a migration source](../mtv-hyperv/host.md). That page lists the host's prerequisites and its cost, about USD 0.47 an hour. Do not copy the host steps into this page. `HYPERV_IP` and `STATE_DIR` stay set, and the VM `ubuntu-src` is running.
- Steps 1 to 3 of [Migrate a Hyper-V VM to OpenShift Virtualization with MTV](../mtv-hyperv/README.md) finished: the SMB CSI driver, the provider `hyperv-source` in `Ready` state, and the shell function `inv` with `VM_ID` and `NETWORK_ID` set. Its prerequisites apply here too.
- `oc` logged in to your cluster as a cluster administrator, with a token, `virtctl`, `jq` and `envsubst`.
- About 30 GiB free in the `lvms-vg1` thin pool.

The cold migration of the same VM is the baseline. Its time varies by run: 3 minutes 8 seconds in one run and 2 minutes 56 seconds in another. The comparison in step 4 uses a cold run made the same day, on the same host and guest.

The Red Hat release notes for MTV 5.0 describe the field as a two-phase transfer in which MTV copies the VHDX files from the SMB share, then virt-v2v customises the guest in place. They label it a Developer Preview feature. No feature gate or ForkliftController setting is needed: the field is on the `Plan` resource of MTV 5.0.0. Source: [MTV 5.0 release notes](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html/release_notes/index), item MTV-5502.

The Hyper-V provider supports cold migration only. The plan still has `type: cold`, so the controller turns the source VM off before it reads the disks. The field changes how the disks are copied, not whether the VM is running. Step 4 measures the effect.

Run the commands from `tutorials/mtv-hyperv-precopy`. Download the files for this tutorial from this page: [openshift-v5-mtv-hyperv-precopy.tar.gz](../../openshift-v5-mtv-hyperv-precopy.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Write a marker in the running guest

Write a file with the current time into the guest and print two checksums, so that you can prove after the migration that the data written just before it arrived. The guest address is reachable only from the host, so the command runs through the host with the guest key.

```sh
hostssh() { ssh -i "$STATE_DIR/key" -o IdentitiesOnly=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ServerAliveInterval=5 -o ServerAliveCountMax=3 "Administrator@$HYPERV_IP" "$@"; }
hostssh 'ssh -i C:\guest -o LogLevel=ERROR -o StrictHostKeyChecking=no -o UserKnownHostsFile=NUL demo@192.168.100.10 "date -u +%FT%TZ > data/precopy-marker.txt; sync; cat data/precopy-marker.txt; sha256sum data/payload.bin data/precopy-marker.txt"'
```

```text
2026-11-13T21:39:55Z
d2b5c2edb0408e774b893c88112f1ee07f65a2135981900c2952374813f02ba1  data/payload.bin
20f90b3962cec5cb9613f8870dc97ee4b2ed3973f1f18cb052ed66f3455ad482  data/precopy-marker.txt
```

Every `hostssh` call prints a `Permanently added` line and a three-line post-quantum key exchange warning from the SSH client on standard error. These warnings are expected, and the output blocks in this page do not show them.

Look at the output. The marker holds a timestamp, and two checksums are printed. Note them. The `payload.bin` checksum and the marker time differ on every run, so your values will not match the ones in this page.

## Step 2: Create the maps and the plan

Create the target namespace `mtv-hv-precopy`, a network map to the pod network, a storage map to `lvms-vg1`, and the plan `hv-precopy` with `preCopySourceDisks: true`. Wait for the plan to be ready.

```sh
envsubst < manifests/01-maps.yaml | oc apply -f -
envsubst < manifests/02-plan.yaml | oc apply -f -
oc wait plan/hv-precopy -n openshift-mtv --for=condition=Ready --timeout=5m
oc get plan hv-precopy -n openshift-mtv -o jsonpath='{.spec.type} {.spec.preCopySourceDisks}{"\n"}'
```

```text
namespace/mtv-hv-precopy created
networkmap.forklift.konveyor.io/hv-precopy-netmap created
storagemap.forklift.konveyor.io/hv-precopy-storagemap created
plan.forklift.konveyor.io/hv-precopy created
plan.forklift.konveyor.io/hv-precopy condition met
cold true
```

Look at the output. The plan is ready, its type is `cold` and `preCopySourceDisks` is `true`. A `Critical` condition would stop the migration. The plan can also show a `NetMapPreservingIPsOnPodNetwork` condition that warns static IPs are not preserved on the pod network. It does not affect this tutorial.

## Step 3: Run the migration and watch the phases

Start the migration. While it runs, read the Hyper-V state of the source VM and the conversion pod's init container log. The loop waits until the init container is running or finished, not just until the pod exists, because the pod is created about 25 seconds before the init container starts. Then `oc logs` prints the log of phase 1.

```sh
oc apply -f manifests/03-migration.yaml
for i in $(seq 1 90); do POD=$(oc get pods -n mtv-hv-precopy -o json | jq -r '.items[] | select(.spec.initContainers[]?.name=="hyperv-disk-copy") | .metadata.name' | head -1); [ -n "$POD" ] && oc get pod "$POD" -n mtv-hv-precopy -o json | jq -e '.status.initContainerStatuses[0].state | has("running") or has("terminated")' >/dev/null 2>&1 && break; sleep 5; done
hostssh 'Get-VM ubuntu-src | Select-Object Name, State | Format-Table -AutoSize'
oc logs "$POD" -n mtv-hv-precopy -c hyperv-disk-copy
oc wait migration/hv-precopy -n openshift-mtv --for=condition=Succeeded --timeout=30m
```

```text
migration.forklift.konveyor.io/hv-precopy created

Name       State
----       -----
ubuntu-src   Off

Pre-copy: converting /hyperv/ubuntu-src.vhdx -> /dev/block0 (qemu-img convert vhdx->raw)
    (0.00/100%)    (1.00/100%)    (2.01/100%)    (3.01/100%)    (4.01/100%)
migration.forklift.konveyor.io/hv-precopy condition met
```

Look at the output. The source VM `ubuntu-src` has the state `Off` while the init container runs. <!-- ev: off-before-copy --> The init container log starts with `Pre-copy: converting /hyperv/ubuntu-src.vhdx -> /dev/block0 (qemu-img convert vhdx->raw)`, then shows a progress percentage from `0.00/100%` upward, and ends with `Pre-copy done: /dev/block0`. <!-- ev: init-container-copy --> A read taken just as the init container starts prints only the first part of the log, as the first output block of this step does: it stops at `(4.01/100%)`. Run the same `oc logs` command again until `Pre-copy done: /dev/block0` appears. Phase 1 took 73 seconds in the first run. Phase 2 is virt-v2v running afterwards in the same pod.

## Step 4: Read the times

Read when the migration started and finished, and the time of each pipeline step. Then read the time at which Hyper-V turned the source VM off from the host's Hyper-V worker log.

```sh
oc get plan hv-precopy -n openshift-mtv -o json | jq -r '.status.migration.vms[0] | "start \(.started)\nend   \(.completed)", (.pipeline[] | "\(.name) \(.started) \(.completed)")'
hostssh 'Get-WinEvent -LogName Microsoft-Windows-Hyper-V-Worker-Admin -MaxEvents 20 | Where-Object Message -like "*ubuntu-src*" | Select-Object TimeCreated, Id, Message | Format-List'
```

```text
start 2026-11-13T20:44:07Z
end   2026-11-13T20:47:48Z
Initialize 2026-11-13T20:44:07Z 2026-11-13T20:44:28Z
PreflightInspection 2026-11-13T20:44:28Z 2026-11-13T20:44:48Z
DiskAllocation 2026-11-13T20:44:48Z 2026-11-13T20:44:52Z
ImageConversion 2026-11-13T20:44:52Z 2026-11-13T20:47:42Z
DiskTransferV2v 2026-11-13T20:47:42Z 2026-11-13T20:47:45Z
VirtualMachineCreation 2026-11-13T20:47:45Z 2026-11-13T20:47:48Z

TimeCreated : 11/13/2026 2:44:23 PM
Id          : 18504
Message     : 'ubuntu-src' was shut down using the Shutdown Integration Component with
              parameters: Force = true, Reason = '' (Virtual machine ID ...)

TimeCreated : 11/13/2026 2:44:19 PM
Id          : 18506
Message     : 'ubuntu-src' shut down was initiated using the Shutdown Integration Component
              (Virtual machine ID ...)
```

The listing in this step is trimmed to the two newest events. Your output holds 8 or more events from the 20-event window, because the earlier start-up events of the VM match the filter too.

Look at the output. The migration `start` and `end` give the plan's total time. The plan has a `PreflightInspection` step of 20 seconds, then `ImageConversion`, which holds the init container copy of phase 1. Hyper-V event times are in the host's local time zone, not in Coordinated Universal Time. The host in the example output was six hours behind, so 14:44 means 20:44Z. Convert them before you compare them with the plan times. <!-- ev: host-local-times -->

Event 18504, "shut down using the Shutdown Integration Component ... Force = true", is the power-off. It came at 20:44:23Z, 16 seconds after the plan started and before any disk was read. <!-- ev: event-18504 --> The source VM is never started again, so the source-off time runs from event 18504 until the VM on OpenShift reaches `Running`. Read that time with:

```sh
oc get vmi ubuntu-src -n mtv-hv-precopy -o json | jq -c '.status.phaseTransitionTimestamps'
```

```text
[{"phase":"Pending","phaseTransitionTimestamp":"2026-11-13T20:47:48Z"},{"phase":"Scheduling","phaseTransitionTimestamp":"2026-11-13T20:47:48Z"},{"phase":"Scheduled","phaseTransitionTimestamp":"2026-11-13T20:47:50Z"},{"phase":"Running","phaseTransitionTimestamp":"2026-11-13T20:47:52Z"}]
```

Look at the output. In the run behind this page the VM on OpenShift was `Running` at 20:47:52Z, so the source VM was off for 3 minutes 29 seconds and the plan took 3 minutes 41 seconds. A second run on a new host, with the same plan, had a plan time of 3 minutes 34 seconds. Event 18504 came at 21:40:27Z, and the VM on OpenShift was `Running` at 21:43:52Z, so the source VM was off for 3 minutes 25 seconds.

A cold migration of the same VM on the same host that day, run with the plan and steps of [part 2](../mtv-hyperv/README.md), had a source-off time of 2 minutes 42 seconds and a plan time of 2 minutes 56 seconds. The cold plan has no `PreflightInspection` step. Its `ImageConversion` took 58 seconds and its `DiskTransferV2v` 91 seconds. With the field set, the migration was about 47 seconds slower in source-off time and 45 seconds slower in total. In MTV 5.0.0 the field does not reduce downtime. <!-- ev: slower-than-cold -->

## Step 5: Check the disk, the marker and the checksum

Confirm that the data PVC uses block mode, which the two-phase path requires, then log in to the migrated VM and compare the marker and the checksums.

```sh
oc get pvc -n mtv-hv-precopy -o custom-columns=NAME:.metadata.name,MODE:.spec.volumeMode,CLASS:.spec.storageClassName
oc wait vmi/ubuntu-src -n mtv-hv-precopy --for=condition=Ready --timeout=15m
vmssh() { virtctl ssh -n mtv-hv-precopy -i "$STATE_DIR/guest" -l demo -t "-o IdentitiesOnly=yes" -t "-o LogLevel=ERROR" -t "-o StrictHostKeyChecking=no" -t "-o UserKnownHostsFile=/dev/null" -c "$1" vm/ubuntu-src; }
for i in $(seq 1 18); do vmssh true >/dev/null 2>&1 && break; sleep 10; done
vmssh 'cat data/precopy-marker.txt; sha256sum data/payload.bin data/precopy-marker.txt'
```

```text
NAME                                        MODE         CLASS
hv-precopy-ubuntu-src-disk-0-lmsdx          Block        lvms-vg1
hyperv-pvc-hyperv-source-hv-precopy-5nklb   Filesystem   
virtualmachineinstance.kubevirt.io/ubuntu-src condition met
2026-11-13T21:39:55Z
d2b5c2edb0408e774b893c88112f1ee07f65a2135981900c2952374813f02ba1  data/payload.bin
20f90b3962cec5cb9613f8870dc97ee4b2ed3973f1f18cb052ed66f3455ad482  data/precopy-marker.txt
```

Look at the output. The listing has two PVCs. The data PVC `hv-precopy-ubuntu-src-disk-0-*` has the mode `Block` and the class `lvms-vg1`. The 1 Gi PVC `hyperv-pvc-...` has the mode `Filesystem`: it is MTV's own working volume, not the VM disk. <!-- ev: block-pvc --> The marker time and both checksums match the values from step 1. <!-- ev: marker-checksums -->

## Clean-up

Delete the migration, the plan, the maps, the plan's Conversion records and the namespace with the migrated VM, and the shell functions. MTV leaves the Conversion records in `openshift-mtv` after the plan is deleted, and their names start with the plan name. The plan field needs no setting to restore, and the ForkliftController is unchanged. Then check that nothing is left.

```sh
oc delete -f manifests/03-migration.yaml --ignore-not-found
envsubst < manifests/02-plan.yaml | oc delete --ignore-not-found -f -
oc get conversion -n openshift-mtv -o name | grep '/hv-precopy-' | xargs -r oc delete -n openshift-mtv
envsubst < manifests/01-maps.yaml | oc delete --ignore-not-found -f -
unset POD
unset -f hostssh vmssh
oc get plan,migration,networkmap,storagemap,conversion -n openshift-mtv | grep -c hv-precopy
oc get ns mtv-hv-precopy 2>&1 | grep -c Active
oc get pv | grep -c mtv-hv-precopy
```

```text
migration.forklift.konveyor.io "hv-precopy" deleted from openshift-mtv namespace
plan.forklift.konveyor.io "hv-precopy" deleted from openshift-mtv namespace
conversion.forklift.konveyor.io "hv-precopy-2320828e-1e00-4b7d-a24f-57a90c58f005-gnqfd" deleted from openshift-mtv namespace
namespace "mtv-hv-precopy" deleted
networkmap.forklift.konveyor.io "hv-precopy-netmap" deleted from openshift-mtv namespace
storagemap.forklift.konveyor.io "hv-precopy-storagemap" deleted from openshift-mtv namespace
No resources found in openshift-mtv namespace.
0
0
0
```

Look at the output. All three counts are `0`. The line `No resources found in openshift-mtv namespace.` can appear before the counts: it comes from the first `oc get` after the delete and is not an error.

Then follow the clean-up of [part 2](../mtv-hyperv/README.md#clean-up) to remove the provider, the secret, the Conversion records of the cold plan and the SMB driver. Finally delete the host with the clean-up block of [part 1](../mtv-hyperv/host.md#clean-up), which runs `teardown.sh` and checks that no `hyperv-mtv` server, subnet, security group or key remains. The host bills until you do.

## Next steps

- Read [Migrate a VM disk to IBM Cloud file storage](../storage-class-migration/README.md) to move the migrated disk to a different storage class.
- Read [Migrate a Hyper-V VM to OpenShift Virtualization with MTV](../mtv-hyperv/README.md) for the cold migration that this page compares against.

## Where these come from

- [MTV 5.0 release notes, item MTV-5502 (Red Hat)](https://docs.redhat.com/en/documentation/migration_toolkit_for_virtualization/5.0/html/release_notes/index)
