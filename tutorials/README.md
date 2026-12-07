# Try new Red Hat OpenShift 5 features with tutorials

Each tutorial runs one new feature of Red Hat OpenShift 5 and OpenShift Virtualization 5.0 on a real cluster, step by step, and states what each step produced.

By the end of this page you will have:

- the list of feature tutorials, grouped by area and in a reading order;
- a pointer to the tutorials to start with;
- the one feature whose tutorial is blocked on OpenShift Virtualization 5.0.0.

![Eight areas of tutorials: platform, AI operations, security, and networking and storage sit in the OpenShift 5 cluster, which OpenShift Virtualization runs on; migration with MTV moves VMs from VMware, Hyper-V or another cluster into running VMs, which backup and restore protects and managing VMs controls.](images/README.drawio.svg)

[Download the diagram (SVG, editable in draw.io)](images/README.drawio.svg). Bold marks a group of tutorials. The numbers match the sections below.

## Terms used in this page

- **OpenShift Virtualization**: the Red Hat OpenShift feature that runs virtual machines next to containers.
- **MTV**: the Migration Toolkit for Virtualization, which moves VMs from other platforms into OpenShift Virtualization.
- **ODF**: OpenShift Data Foundation, Red Hat's storage add-on built on Ceph.

Each tutorial has its own "Terms used in this page" section. [What is new in Red Hat OpenShift 5 and what was tried](../docs/whats-new.md) lists every feature, including the ones that could not be run.

## 1. Platform

- [Update an OpenShift 4.22 cluster to 5.0 in place](inplace-update/README.md)
- [Check RHEL CoreOS 10 changes on OpenShift 5 nodes](rhcos-10/README.md)
- [Live migrate VMs between RHCOS 9 and 10 nodes](vm-live-migration-rhcos/README.md)

## 2. AI operations

- [Connect OpenShift Lightspeed to IBM watsonx.ai](lightspeed/README.md)
- [Fix a failing deployment with the OpenShift Lightspeed agent](lightspeed/agent.md)
- [Connect Claude Code to the OpenShift 5 MCP server](mcp-server/README.md)

## 3. Security

- [Check post-quantum TLS key exchange in OpenShift 5](post-quantum-tls/README.md)
- [Require signed operator images with OLM v1 in OpenShift 5](olm-v1-signatures/README.md)
- [Control who can create VMs with role aggregation opt-out](role-aggregation-opt-out/README.md)

## 4. Backup and restore

- [Read changed blocks from ODF VM disk snapshots](csi-changed-block-tracking/README.md)
- [Run incremental VM backups in OpenShift Virtualization](incremental-vm-backup/README.md)
- [Snapshot a multi-disk VM with a volume group snapshot](group-snapshots/README.md)
- [Restore one file into a running OpenShift VM guest](vm-file-restore/README.md)

## 5. Running VMs

- [Hot swap a running VM network in OpenShift Virtualization](vm-network-hot-swap/README.md)
- [Hot plug disks and swap ISOs in OpenShift Virtualization](vm-disk-hotplug/README.md)
- [Run a pool of identical VMs in OpenShift Virtualization](vm-pool/README.md)
- [Give console access to one VM with the VM console proxy](vm-console-proxy/README.md)
- [Control VM power and media with KubeVirt Redfish](vm-redfish/README.md)
- [Run more VMs on a node with swap in OpenShift Virtualization](vm-density-swap/README.md)
- [Move OpenShift Virtualization VMs to machine type 9.8.0](vm-machine-type/README.md)

## 6. Managing VMs

- [Manage OpenShift Virtualization with the platform autopilot](virt-autopilot/README.md)
- [Monitor VMs with OpenShift Virtualization 5 dashboards](vm-dashboards/README.md)
- [Migrate an OpenShift VM disk to IBM Cloud file storage](storage-class-migration/README.md), with [Install the IBM Cloud File Storage CSI driver on OpenShift](storage-class-migration/file-csi.md)
- [Set a default network for VMs in OpenShift Virtualization](project-default-network/README.md)
- [Create VMs from native templates in OpenShift Virtualization](vm-templates/README.md). This tutorial is blocked: on OpenShift Virtualization 5.0.0 the template request never finishes, so steps 4 to 8 have no captured output.

## 7. Migration with MTV

- [Migrate a VMware VM to OpenShift Virtualization with MTV 5.0](mtv-vsphere/README.md)
- [Load VDDK into MTV 5.0 and migrate with and without it](mtv-vsphere-vddk/README.md)
- [Use MTV 5.0 plan options to migrate vSphere VMs to OpenShift](mtv-vsphere-options/README.md)
- [Migrate a VMware VM into a primary UDN with MTV 5.0](mtv-primary-udn/README.md)
- [Build a Hyper-V host on IBM Cloud VPC as a migration source](mtv-hyperv/host.md)
- [Migrate a Hyper-V VM to OpenShift Virtualization with MTV](mtv-hyperv/README.md)
- [Check what Hyper-V disk pre-copy does in MTV 5.0](mtv-hyperv-precopy/README.md)
- [Live migrate a VM between OpenShift clusters with MTV](mtv-cross-cluster-live/README.md)

## 8. Networking and storage

- [Route traffic with Gateway API 1.5.1 on OpenShift 5.0](gateway-api/README.md)
- [Pin an HAProxy version on an OpenShift 5.0 router](ingress-haproxy-version/README.md)
- [Build a bridge on a found NIC with an NMState policy](nmstate-templating/README.md)
- [Add disks to LVM Storage with dynamic device discovery](lvm-device-discovery/README.md)
- [Check five small OpenShift 5.0 platform changes](small-5-0-changes/README.md)
- [Find SELinux mount conflicts before OpenShift 5.1](selinux-mount-readiness/README.md)

## Where these come from

- Red Hat OpenShift Container Platform 5.0 release notes: [https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes)
