# What is new in Red Hat OpenShift 5 and what was tried

What Red Hat OpenShift 5 adds, from Red Hat's release notes and launch posts, and which features were run on a test cluster, with a link to each tutorial.

Red Hat OpenShift 5 became generally available on 9 November 2026.

Nothing here has been tried unless the entry says so.

By the end of this page you will know:

- what Red Hat added in OpenShift 5, by area;
- which features were run on a test cluster, and where;
- which features could not be run, and why.

![OpenShift 5 features from the release notes are tried on three test clusters: the single-node cluster holds VM, operations, security and networking features, the two-node cluster holds networking, migration and storage features, and the three-node cluster with OpenShift Data Foundation holds backup features.](images/whats-new.drawio.svg)

[Download the diagram (SVG, editable in draw.io)](images/whats-new.drawio.svg). Bold marks what was tried on that cluster.

1. The single-node cluster ran the VM, operations, security and networking features, and the migrations into it.
2. The two-node cluster ran the features that need two nodes: network hot swap, live migration, swap and LVM device discovery.
3. The three-node cluster with OpenShift Data Foundation ran the backup features that need the Ceph RBD storage driver.

## Terms used in this page

- **Generally available (GA)**: Red Hat supports the feature in production.
- **Technology Preview**: a Red Hat support level. Red Hat does not support these features under production service level agreements.
- **Developer Preview**: the Red Hat support level that precedes Technology Preview, with no support commitment.
- **OpenShift Data Foundation (ODF)**: Red Hat's storage add-on, built on Ceph, which supplies the Ceph RBD and CephFS storage drivers.
- **Migration Toolkit for Virtualization (MTV)**: the Red Hat tool that moves VMs from other platforms into OpenShift Virtualization.

## Release

- Generally available on 9 November 2026. It was announced at KubeCon + CloudNativeCon North America. It is the first major version in seven years.
- A 4.22 cluster can update to it in place, with no reinstall and no workload move.
- Each release has a five-year lifecycle. Extended support now also covers Advanced Cluster Security, Service Mesh, Pipelines and GitOps.

## Platform

- **RHEL CoreOS 10 for new clusters.** A cluster updated from 4.22 stays on RHCOS 9 until the administrator moves it to the RHEL 10 stream. A standalone cluster runs one stream on all its nodes.
  - *Seen on the single-node test cluster:* RHCOS 10.2 with kernel 6.12, Kubernetes 1.36.5 and CRI-O 1.36.7.
- **etcd** now takes a snapshot every 5,000 changes, which means less disk writing. This comes from the OKD 5.0 notes.
- **SELinux mount readiness checks** prepare clusters for a change in mount handling planned for 5.1. This comes from the OKD 5.0 notes.

## AI-driven operations

- **OpenShift Lightspeed as an agent.** It goes beyond chat: it troubleshoots by itself, finds unusual behaviour, analyses log streams, and runs fixes that an administrator approves. All of this happens in the console.
- **Update risk assessment.** Lightspeed checks how ready the cluster and its add-ons are before an update.
- **MCP server.** Gives AI tools access to the cluster. It includes a "netedge" toolset for networking, first seen in 4.22.

## Security and sovereignty

- **Post-quantum encryption.** Every Go-based TLS server in the platform offers ML-KEM key exchange, including control plane traffic.
- **Hardened tenant isolation** for sovereign deployments, covering strict network separation and identity separation.
- **Wider certificate management** and better support for clusters with no internet access.
- **Signature checks for operator images.** OLM v1 enforces the node's sigstore image policy when it pulls catalogs and operator bundles. On 5.0.1 the default policy checks only the OpenShift release images; operators are checked only when an administrator adds a `ClusterImagePolicy`. See the [tutorial](../tutorials/olm-v1-signatures/README.md).

## Workloads and hardware

- **GPU slicing** shares GPUs between AI inference and other workloads.
- **Dynamic resource allocation (DRA)** improves GPU and network device handling.
- **Closer integration** of OpenShift Virtualization management and GitOps build pipelines.

## Storage and backup

- **Changed Block Tracking** (technology preview, from the OKD 5.0 notes). Enables incremental backups by reading only the blocks that changed.
- **Group snapshots** (generally available, technology preview since 4.18). Snapshot several disks at the same moment.

## Networking

- **Gateway API 1.5.1** features.
- **Dual-stack networking on AWS** is now generally available.

## Topologies and infrastructure

- **Two-node clusters with fencing** are now generally available.
- **vSphere:** in-place upgrade from vCenter 8 to 9 without redeploying. Adding VM worker nodes from other platforms is generally available.
- **Nutanix AOS 7.6** support.
- **O-Cloud Manager** (technology preview).
- IBM Power and IBM Z / LinuxONE improvements.

## Released at the same time

OpenShift Dev Spaces 3.31, OpenShift GitOps 1.22 (its Argo CD console plug-in is now generally available), Service Mesh 3.5, Trusted Artifact Signer 1.5 and Developer Hub 2.1.

## Test backlog

The table lists the features that can be tried on the test clusters. The test clusters are a single-node cluster, a two-node cluster, a three-node cluster with OpenShift Data Foundation and, for the in-place update, a 4.22 cluster that has since been deleted. The three-node cluster was destroyed on 16 November 2026. Items 12 onwards were added after checking the cluster and the add-on release notes.

Table 1. Features chosen for testing, with the result

| # | Feature | Why it is worth testing | Runs on a test cluster? | Status |
|---|---------|-------------------------|-----------------|--------|
| 1 | Changed Block Tracking | Incremental VM backup. On ODF 4.22.7 with OpenShift 5.0.1 the sidecar is added only after the `SnapshotMetadataService` definition also serves `v1alpha1`; after that the allocated and changed blocks of VM disk snapshots came back and a full plus incremental backup rebuilt the second snapshot | Yes: on the three-node ODF cluster (Ceph RBD); the single-node cluster has no driver with it | [Done](../tutorials/csi-changed-block-tracking/README.md) |
| 2 | Group snapshots | Consistent snapshot of a VM with several disks. On ODF 4.22.7 only CephFS volumes can use it; a group of Ceph RBD volumes never became ready (the RBD sidecar reads `v1beta2` and OpenShift 5.0.1 serves `v1`) | Yes: on the three-node ODF cluster; the single-node cluster has no driver with group snapshots | [Done](../tutorials/group-snapshots/README.md) |
| 3 | Lightspeed agent and update risk assessment | The headline feature of the release | Yes: chat on watsonx.ai, the agent on Anthropic | [Done](../tutorials/lightspeed/README.md), [agent](../tutorials/lightspeed/agent.md) |
| 4 | MCP server | Lets Claude and other AI tools work with the cluster, including the new `kubevirt` toolset for VMs | Yes | [Done](../tutorials/mcp-server/README.md) |
| 5 | Post-quantum TLS | Check what the API server and ingress actually offer | Yes | [Done](../tutorials/post-quantum-tls/README.md) |
| 6 | RHCOS 10 | What changed on the node: kernel, tools, defaults | Yes | [Done](../tutorials/rhcos-10/README.md) |
| 7 | Operator image signature checks (OLM v1) | Supply-chain control for add-ons | Yes | [Done](../tutorials/olm-v1-signatures/README.md) |
| 8 | Gateway API 1.5.1 | Ingress replacement, in use alongside Virtualization | Yes | [Done](../tutorials/gateway-api/README.md) |
| 9 | In-place update from 4.22 | The upgrade path most customers will take | Run on a throwaway 4.22 cluster | [Done](../tutorials/inplace-update/README.md) |
| 10 | Two-node clusters with fencing | A small, highly available footprint | No: needs two servers | Not started |
| 11 | DRA and GPU slicing | AI workloads | No: needs GPUs | Not started |
| 12 | Virt platform autopilot (OpenShift Virtualization 5.0) | Switches on managed features for VM clusters one annotation at a time. Most options are upstream previews and several reboot the node; logging fails on 5.0.0 | Yes, for the no-reboot options | [Done](../tutorials/virt-autopilot/README.md) |
| 13 | Incremental VM backup (QEMU changed block tracking) | Full and incremental backup of a running VM, without needing storage driver support. May give the backup that #1 cannot | Yes: alpha feature switch on the add-on, turned off again cleanly | [Done](../tutorials/incremental-vm-backup/README.md) |
| 14 | VM file restore | Restores single files from a VM snapshot into the running VM. Needs an ext4 or xfs guest | Yes | [Done](../tutorials/vm-file-restore/README.md) |
| 15 | VM dashboards, alerts and incident detection | Nine ready-made VM dashboards, new alerts and the troubleshooting panel | Yes: already installed | [Done](../tutorials/vm-dashboards/README.md) |
| 16 | Native VM templates (GA) | Make a template from a VM, then VMs from the template. Replaces OpenShift Templates | No: on 5.0.0 a template request never finishes (`VirtualMachineSnapshotContent is not cached`) | Blocked: product defect |
| 17 | VM network hot swap | Change a running VM's secondary network without a restart | Yes, on the two-node cluster since it gained a second node: one patch live migrated the VM in one second and moved its connectivity to the new network. A Linux bridge with STP on adds 30 seconds | [Done](../tutorials/vm-network-hot-swap/README.md) |
| 18 | Hot-plugged disks and CD-ROM swap | Add or remove disks and change an ISO on a running VM | Yes | [Done](../tutorials/vm-disk-hotplug/README.md) |
| 19 | VirtualMachinePool | A fixed-size pool of identical VMs, for VDI and test farms. Upstream KubeVirt; Red Hat does not document it in 5.0 | Yes | [Done](../tutorials/vm-pool/README.md) |
| 20 | VM console proxy | Issues short-lived VNC tokens for one VM, so a user can open that VM's console with no other cluster access | Yes | [Done](../tutorials/vm-console-proxy/README.md) |
| 21 | Role aggregation opt-out (preview) | VM rights are granted on purpose instead of being added to the default roles. Turns off again cleanly | Yes | [Done](../tutorials/role-aggregation-opt-out/README.md) |
| 22 | Storage class migration for VMs | Moves a stopped VM's disks to another storage class. On 5.0.0 a disk made from `dataVolumeTemplates` with a `sourceRef` was rebuilt from the golden image and its data lost | Yes, with IBM Cloud File Storage as the target | [Done](../tutorials/storage-class-migration/README.md) |
| 23 | MTV 5.0 migration types and providers | Live migration type, conversion-only plans, Hyper-V provider, vSphere copy offload | vSphere cold and warm: yes, over Transit Gateway. Hyper-V cold: yes, with a Windows host on a VPC virtual server. `live` and copy offload: no | vSphere: [Done](../tutorials/mtv-vsphere/README.md). Hyper-V: [Done](../tutorials/mtv-hyperv/host.md) |
| 24 | Live migration between clusters | Moves a running VM from one cluster to another | Yes: a second single-node cluster was built for it, which later gained a node and became the two-node cluster | [Done](../tutorials/mtv-cross-cluster-live/README.md) |
| 25 | Project default network for VMs | A namespace setting picks the network that VMs created in the console join; `oc apply` ignores it | Yes | [Done](../tutorials/project-default-network/README.md) |
| 26 | MTV 5.0 VDDK upload and copy appliance | Upload the VDDK archive in the provider wizard. Unsupported copy appliance for cold migration with no VDDK | Yes: cold with VDDK, cold without VDDK and cold with the copy appliance on the single-node cluster | [Done](../tutorials/mtv-vsphere-vddk/README.md) |
| 27 | Deprecated machine types `pc-q35-rhel7` and `rhel8` | Red Hat deprecates the old VM machine types in 5.0. Move VMs to `pc-q35-rhel9.8.0` by hand or with the bulk Job; each move restarts the VM | Yes: VMs on `pc-q35-rhel8.6.0`, moved and rolled back on the single-node cluster | [Done](../tutorials/vm-machine-type/README.md) |
| 28 | HAProxy version pinning for Ingress Controllers | Pin an Ingress Controller to HAProxy 2.8 or 3.2. 3.2 returns 414 and 431 for oversized requests where 2.8 returns 400 | Yes: a second Ingress Controller on `HostNetwork` ports | [Done](../tutorials/ingress-haproxy-version/README.md) |
| 29 | KubeVirt Redfish | Manage VM power and ISO virtual media with Redfish calls, now generally available in OpenShift Virtualization 5.0 | Yes: deployed on the single-node cluster, power off and on, ISO insert and eject | [Done](../tutorials/vm-redfish/README.md) |
| 30 | SELinux mount readiness alert before 5.1 | Warns about pods whose shared volumes would break when 5.1 changes SELinux mount behaviour | Yes: on the single-node cluster the alert did not fire for `lvms-vg1` (`seLinuxMount: false`); with a stand-in CSIDriver that sets `seLinuxMount: true` it went pending, then firing, then cleared after the fix | [Done](../tutorials/selinux-mount-readiness/README.md) |
| 31 | NMState policy templating and dynamic matching | Write one NMState policy that finds the VM NIC by its subnet gateway and builds a Linux bridge on it, instead of one policy per node. Technology Preview, and not new in 5.0: the 4.21 and 4.22 guides carry the same notice | Yes: bridge built, no-match policy and clean-up run on the two-node cluster | [Done](../tutorials/nmstate-templating/README.md) |
| 32 | MTV 5.0 plan options for vSphere migrations | Stored LUKS secret, excluded disks, deep inspection, access mode on storage maps, no nested virtualization, node selector for the convertor pods, and resume after a failed conversion. The file storage class cannot copy with `ReadWriteMany` (importer pods run out of memory), and deep inspection fails on a btrfs root | Yes: cold and warm migrations of two VMs from the lab vCenter to the single-node cluster | [Done](../tutorials/mtv-vsphere-options/README.md) |
| 33 | Five small OpenShift 5.0 changes | Scratch space follows the storage class of the target volume and can be overridden in `HyperConverged`, the Operator Update Planner console page, the etcd quota (8 GiB, read and dry run only) and the boot loader update service. The detached-disk fix is not present on Virtualization 5.0.0: the disk is deleted with the VM. UDN scale metrics were left out because enabling them restarts OVN-Kubernetes | Yes: on the single-node cluster, with the clean-up step run | [Done](../tutorials/small-5-0-changes/README.md) |
| 34 | MTV 5.0 into a primary UDN | Migrates two vSphere VMs into a namespace with a primary user-defined network. The static IP and MAC were kept (.251) only because the source VMs were running when the plans were created; vCenter clears guest IPs at power-off, so plans for powered-off VMs warn and the UDN allocates a new address. Technology Preview | Yes: on the single-node cluster, with the clean-up step run | [Done](../tutorials/mtv-primary-udn/README.md) |
| 35 | Hyper-V disk pre-copy (`preCopySourceDisks`) | Developer Preview field on the MTV 5.0.0 Plan. It does not copy while the source VM runs: the plan powers the VM off first and an init container then converts the VHDX to a raw block PVC. It does not reduce downtime in 5.0.0; the source VM was off about 47 seconds longer than in a cold migration on the same host | Yes: on the single-node cluster with a Hyper-V host on a VPC virtual server, two runs and the clean-up step run | [Done](../tutorials/mtv-hyperv-precopy/README.md) |
| 36 | LVM Storage dynamic device discovery | Switch an LVMCluster from `Static` to `Dynamic` discovery so that a disk added after the volume group exists joins it | Yes, on the second node of the two-node cluster with a loop device as the new disk: `Static` ignored it, `Dynamic` added it within one scan. LVM Storage cannot remove it again, so the removal is by hand and the thin pool stays larger | [Done](../tutorials/lvm-device-discovery/README.md) |
| 37 | VM density with node swap | Provision swap on a worker node and set a 150 percent memory overcommit so that the node accepts more VMs | Yes, on the second node of the two-node cluster (the only node in the worker pool): 11 of 12 VMs of 32 GiB ran, against 7 with no overcommit, and the VM pods held 36.9 GiB of swap under memory pressure. The swap `MachineConfig` reboots the node | [Done](../tutorials/vm-density-swap/README.md) |
| 38 | VM live migration between RHCOS 9 and RHCOS 10 nodes | A node pool on the `rhel-9` stream next to nodes on `rhel-10`, with a running VM migrated both ways | Yes, on the two-node cluster: node 2 in its own pool on RHCOS 9.8, node 1 on RHCOS 10.2; the VM moved each way in one second with the same VMI and boot time. Red Hat does not support a mixed standalone cluster. The reboots moved the node address onto a NIC with no internet once, which stopped the rebase | [Done](../tutorials/vm-live-migration-rhcos/README.md) |

## Where these come from

- [OpenShift Container Platform 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes)
- [What's new in Red Hat OpenShift 5](https://www.redhat.com/en/blog/announcing-red-hat-openshift-5) (Red Hat blog)
- [Red Hat press release](https://www.redhat.com/en/about/press-releases/red-hat-openshift-5-transforms-hybrid-cloud-operations-real-time-intelligence-and-zero-trust-security)
- [What's new in Red Hat OpenShift 5 for developers](https://developers.redhat.com/articles/2026/11/09/red-hat-openshift-5-for-developers)
- [OKD 5.0 release notes](https://okd.io/blog/2026/09/17/okd-5.0-release-notes/)
- [ITOps Times](https://itopstimes.com/openshift/red-hat-openshift-5-hits-general-availability-with-agentic-troubleshooting-post-quantum-crypto-and-a-longer-support-window/)
- [SiliconANGLE](https://siliconangle.com/2026/11/09/red-hat-adds-agentic-ai-operations-stronger-security-in-openshift-5-and-rhel-updates/)
