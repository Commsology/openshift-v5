# Check RHEL CoreOS 10 changes on OpenShift 5 nodes

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Find which RHEL CoreOS stream your OpenShift 5 nodes run, then read the kernel, CPU baseline, container runtime, crypto policy and tools that RHCOS 10 changes.

Time: 10 minutes

By the end of this tutorial you will have:

- the stream that the cluster uses by default and the stream that each machine config pool uses;
- the operating system version, kernel and update method of a node;
- a check that the node's CPU meets the RHCOS 10 requirement;
- the container runtime, cgroup and crypto policy defaults of the node;
- a list of the troubleshooting tools on the node, with Toolbx found;
- the field that makes a machine config pool use one stream.

![A cluster with an OSImageStream named cluster whose default is rhel-10. The machine config pools master and worker set no stream and follow the default, so a node boots the rhel-coreos-10 image from the release. Node 1 runs RHCOS 10.2 with kernel 6.12. A temporary oc debug pod on the node reads the container runtime (crun, cgroup v2), the crypto policy (DEFAULT, TLS 1.2), the CPU levels and the debug tools.](images/rhcos-10.drawio.svg)

[Download the diagram](images/rhcos-10.drawio.svg) to open and edit it in draw.io.

Bold labels are created in this tutorial (only the temporary debug pod). Grey labels were already there, and the tutorial reads them.

1. A temporary `oc debug node` pod runs read-only commands in the node's file system and removes itself afterwards (steps 2 and 4 to 7).
2. The `OSImageStream` named `cluster` has `rhel-10` as its default stream and lists `rhel-10` and `rhel-9` as available (step 1).
3. The pools `master` and `worker` set no `osImageStream`, so they follow the default (steps 1 and 8).
4. The release carries one image for each stream, `rhel-coreos` and `rhel-coreos-10` (step 3).
5. The boot image of the node has the same digest as the `rhel-coreos-10` image (steps 2 and 3).
6. The container runtime is `crun` and the cgroup file system is `cgroup2fs` (step 5).
7. The crypto policy is `DEFAULT`, with TLS 1.2 as the minimum (step 6).
8. The node's CPU lists the `x86-64-v2`, `x86-64-v3` and `x86-64-v4` levels (step 4).
9. The node has `toolbox`, `strace` and `ss`, and lacks `tcpdump`, `vim` and `wget` (step 7).

## Terms used in this page

- **RHCOS**: Red Hat Enterprise Linux CoreOS. The operating system on every OpenShift node. RHCOS 10 is based on RHEL 10, and RHCOS 9 on RHEL 9.
- **Stream**: a named set of node operating system images. OpenShift 5.0 offers `rhel-9` and `rhel-10`.
- **OSImageStream**: the cluster-wide resource that lists the streams in the release and names the default one.
- **Machine config pool**: a group of nodes that receive the same machine configuration and operating system image. A single-node cluster has a `master` pool and an empty `worker` pool.
- **Crypto policy**: a system-wide setting that sets the minimum protocol versions, key sizes and algorithms for OpenSSL, OpenSSH and other libraries on the node.
- **Toolbx**: an upstream tool that creates a persistent container on the node for debugging tools that the node image does not include.
- **x86-64-v2, x86-64-v3**: named sets of x86-64 CPU instructions. Each level adds instructions to the one before it.

## Before you begin

You need:

- A cluster running OpenShift 5.0 or later, and `oc` logged in as `cluster-admin`.
- Permission to start a debug pod on a node. `oc debug node` starts a temporary pod that mounts the node's file system and removes itself when you exit.

This tutorial changes nothing on the cluster. In OpenShift 5.0, a cluster runs one stream on all of its nodes. A cluster installed at 5.0 starts on RHCOS 10, and a cluster updated from 4.22 stays on RHCOS 9 until an administrator changes the stream ([OpenShift 5.0 release notes, RHCOS, openshift-docs source](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/rn-ocp-release-notes-new-features.adoc)).

## Step 1: Find the stream the cluster and each pool use

Read the default stream and the streams the release carries, then the stream set on each machine config pool, then the nodes.

```sh
oc get osimagestream cluster -o jsonpath='default: {.spec.defaultStream}{"\n"}{range .status.availableStreams[*]}available: {.name}{"\n"}{end}'
oc get mcp -o custom-columns=POOL:.metadata.name,STREAM:.spec.osImageStream.name,MACHINES:.status.machineCount
oc get node -o wide
```

```text
default: rhel-10
available: rhel-10
available: rhel-9
POOL     STREAM   MACHINES
master   <none>   1
worker   <none>   0
NAME                                   STATUS   ROLES                         AGE   VERSION   INTERNAL-IP   EXTERNAL-IP   OS-IMAGE                                                     KERNEL-VERSION                          CONTAINER-RUNTIME
sno-v5-host1.sno-v5.ibmcloud.private   Ready    control-plane,master,worker   20h   v1.36.5   10.243.0.5    <none>        Red Hat Enterprise Linux CoreOS 10.2.20261102-1 (Coughlan)   6.12.0-211.73.1.el10_2.x86_64 (amd64)   cri-o://1.36.7-202610292257.p2.g9186725.assembly.stream.el10
```

The first command shows the default stream and the two streams in the release, `rhel-10` and `rhel-9`. The pool `STREAM` column shows `<none>` when a pool has no stream of its own and follows the default. The `OS-IMAGE` column of the node list shows the RHCOS version that each node runs.

<!-- ev: osimagestream -->

## Step 2: Read the OS, kernel and update method of a node

Set `NODE` to a node name, then open a debug session that runs read-only commands in the node's root file system.

```sh
NODE=$(oc get node -o name | head -1)
oc debug $NODE -q -- chroot /host sh -c 'grep -E "^(NAME|VERSION|VERSION_ID|PLATFORM_ID)=" /etc/os-release; uname -r; rpm-ostree status'
```

```text
NAME="Red Hat Enterprise Linux CoreOS"
VERSION="10.2.20261102-1 (Coughlan)"
VERSION_ID="10.2"
PLATFORM_ID="platform:el10"
6.12.0-211.73.1.el10_2.x86_64
State: idle
Deployments:
* ostree-unverified-registry:quay.io/openshift-release-dev/ocp-v5.0-art-dev@sha256:686dd69a35512cae552633cfd0674734e48feff293d53af14aa1e77ec3cad197
                   Digest: sha256:686dd69a35512cae552633cfd0674734e48feff293d53af14aa1e77ec3cad197
                  Version: 10.2.20261102-1 (2026-11-02T22:20:07Z)
```

`PLATFORM_ID` is `platform:el10` on RHCOS 10 and `platform:el9` on RHCOS 9. The kernel on RHCOS 10.2 is 6.12. The `rpm-ostree status` output names the image that the node booted, which is a container image from `quay.io/openshift-release-dev`.

<!-- ev: os-kernel -->
<!-- ev: update-method -->

## Step 3: Match the boot image to the release payload

Print the images that the release carries for each stream and compare the `rhel-coreos-10` digest with the digest in the `rpm-ostree status` output.

```sh
oc adm release info --image-for=rhel-coreos
oc adm release info --image-for=rhel-coreos-10
```

```text
quay.io/openshift-release-dev/ocp-v5.0-art-dev@sha256:0d187b188d5c3b89b0a3c09f72eef295585185fe88354858f8f7c0a445bb45ba
quay.io/openshift-release-dev/ocp-v5.0-art-dev@sha256:686dd69a35512cae552633cfd0674734e48feff293d53af14aa1e77ec3cad197
```

The `rhel-coreos-10` image reference ends in the same `sha256` digest as the deployment in step 2. The `rhel-coreos` reference is the RHCOS 9 image.

<!-- ev: boot-image -->

## Step 4: Check the CPU baseline

RHCOS 10 is built on RHEL 10, which raises the minimum CPU level. Red Hat's pages for OpenShift 5.0 state the level in two ways. The installation requirements page states: "x86-64 architecture requires x86-64-v2 ISA". The page on updating nodes to RHCOS 10 states: "x86-64-v2 CPUs are not compatible with RHCOS 10.x, and must be replaced with newer CPUs before initiating an update to RHCOS 10.x" ([Updating the cluster to RHCOS 10.x, openshift-docs source](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/mco-image-streams-updating.adoc)). Read the CPU levels that the node's C library accepts.

```sh
oc debug $NODE -q -- chroot /host sh -c 'grep -m1 "model name" /proc/cpuinfo; /lib64/ld-linux-x86-64.so.2 --help | grep "x86-64-v"'
```

```text
model name	: Intel(R) Xeon(R) Gold 6426Y
  x86-64-v4 (supported, searched)
  x86-64-v3 (supported, searched)
  x86-64-v2 (supported, searched)
```

The node's CPU model and one line for each level it supports are shown. In the output, `x86-64-v2`, `x86-64-v3` and `x86-64-v4` are all listed as supported, so the node meets either reading of the baseline. A node whose list stops at `x86-64-v2` meets only the first reading of the baseline.

<!-- ev: cpu-levels -->
<!-- ev: cpu-docs -->

## Step 5: Read the container runtime and cgroup defaults

RHCOS 10 has no `runc`. Pools that set `runc` as the default runtime cannot move to RHCOS 10. Read the runtime on the node and the cgroup version.

```sh
oc debug $NODE -q -- chroot /host sh -c 'command -v crun runc; crun --version | head -1; grep -rh default_runtime /etc/crio/crio.conf.d/; stat -fc "cgroup filesystem: %T" /sys/fs/cgroup; cat /proc/cmdline'
```

```text
/usr/bin/crun
crun version 1.30.1
default_runtime = "crun"
  "default_runtime"
cgroup filesystem: cgroup2fs
BOOT_IMAGE=(hd3,gpt3)/boot/ostree/rhcos-89b7ef8e5fd644347f1d640fb19d6d698a7f9b9d701c80323d2cc701859d9746/vmlinuz-6.12.0-211.73.1.el10_2.x86_64 ignition.platform.id=metal ip=02-00-01-bf-92-4b:dhcp ostree=/ostree/boot.0/rhcos/89b7ef8e5fd644347f1d640fb19d6d698a7f9b9d701c80323d2cc701859d9746/0 root=UUID=910678ff-f77e-4a7d-8d53-86f2ac47a823 rw rootflags=prjquota boot=UUID=1860dd9b-755f-40f5-9a31-2c3871a1ef9a schedstats=enable systemd.unified_cgroup_hierarchy=1 cgroup_no_v1=all psi=1
```

`command -v` prints a path for `crun` and nothing for `runc`. CRI-O sets `default_runtime = "crun"`. The `grep` also prints a second line, `"default_runtime"`, which is the setting name on its own. The cgroup file system type is `cgroup2fs`, and the kernel command line carries `cgroup_no_v1=all`, which turns cgroup v1 off.

<!-- ev: runtime-cgroup -->
<!-- ev: runc-removed -->

## Step 6: Read the crypto policy and other changed defaults

Read the active crypto policy, the TLS minimum that OpenSSL takes from it, and the versions of OpenSSL and OpenSSH.

```sh
oc debug $NODE -q -- chroot /host sh -c 'update-crypto-policies --show; grep -E "^(TLS|DTLS).MinProtocol" /etc/crypto-policies/back-ends/opensslcnf.config; grep -E "^(sha1_in_certs|min_rsa_size|min_dh_size)" /usr/share/crypto-policies/policies/DEFAULT.pol; rpm -q openssl openssh-server NetworkManager; iptables --version; ls /etc/sysconfig/network-scripts'
```

```text
DEFAULT
TLS.MinProtocol = TLSv1.2
DTLS.MinProtocol = DTLSv1.2
min_dh_size = 2048
min_rsa_size = 2048
sha1_in_certs = 0
openssl-3.5.8-2.el10_2.x86_64
openssh-server-9.9p1-29.el10_2.x86_64
NetworkManager-1.56.0-3.el10_2.x86_64
iptables v1.8.11 (nf_tables)
ls: cannot access '/etc/sysconfig/network-scripts': No such file or directory
error: non-zero exit code from debug container
```

The policy is `DEFAULT`. OpenSSL takes `TLSv1.2` as its minimum protocol. The `DEFAULT` policy sets `sha1_in_certs = 0`, which rejects SHA-1 signatures in certificates, and sets RSA and DH minimum sizes of 2048 bits. The `iptables` command is the `nf_tables` variant. The last command prints an error because `/etc/sysconfig/network-scripts` does not exist: RHCOS 10 has no ifcfg network scripts. `oc debug` then reports `error: non-zero exit code from debug container`, because that last command failed.

<!-- ev: crypto-policy -->
<!-- ev: network-defaults -->

## Step 7: List the troubleshooting tools and find Toolbx

Check which common tools are on the node, and which Toolbx commands are available.

```sh
oc debug $NODE -q -- chroot /host sh -c 'for t in strace ss ip dig lsof lspci tmux rsync tcpdump vim wget sos sosreport toolbox; do printf "%s: " $t; command -v $t || echo missing; done; toolbox --help | head -8; toolbox list'
```

```text
strace: /usr/bin/strace
ss: /usr/sbin/ss
ip: /usr/sbin/ip
dig: /usr/bin/dig
lsof: /usr/bin/lsof
lspci: /usr/sbin/lspci
tmux: /usr/bin/tmux
rsync: /usr/bin/rsync
tcpdump: missing
vim: missing
wget: missing
sos: /usr/sbin/sos
sosreport: missing
toolbox: /usr/bin/toolbox
toolbox - Tool for interactive command line environments on Linux

Common commands are:
create    Create a new Toolbx container
enter     Enter an existing Toolbx container
list      List all existing Toolbx containers and images

Go to https://containertoolbx.org/ for further information.
```

`strace`, `ss`, `ip`, `dig`, `lsof`, `lspci`, `tmux`, `rsync`, `sos` and `toolbox` are on the node. `tcpdump`, `vim`, `wget` and the `sosreport` command are missing. `toolbox list` prints nothing because no Toolbx container exists yet. Red Hat's procedure for a package that the node lacks is `nsenter -a -t 1` inside a debug pod, then `toolbox enter -y`, then `dnf install -y <package>` ([Installing packages to a Toolbx container in RHCOS 10.x, openshift-docs](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/support-installing-packages-to-a-toolbox-container.adoc)). `toolbox enter` creates a container and pulls an image, so this tutorial does not run it.

<!-- ev: host-tools -->
<!-- ev: toolbx-docs -->

## Step 8: Read how a machine config pool selects a stream

A pool uses the cluster default stream until its `spec.osImageStream` is set. Read the field's description and the selectors of the pool, which a stream setting would act on.

```sh
oc explain machineconfigpool.spec.osImageStream | sed -n 1,20p
oc get mcp -o jsonpath='{range .items[*]}{.metadata.name}{" nodeSelector="}{.spec.nodeSelector.matchLabels}{"\n"}{end}'
```

```text
GROUP:      machineconfiguration.openshift.io
KIND:       MachineConfigPool
VERSION:    v1

FIELD: osImageStream <Object>


DESCRIPTION:
    osImageStream specifies an OS stream to be used for the pool.
    
    This field can be optionally set to a known OSImageStream name to change the
    OS and Extension images with a well-known, tested, release-provided set of
    images.
    This enables a streamlined way of switching the pool's node OS to a
    different version
    than the cluster default, such as transitioning to a major RHEL version.
    
    When set, the referenced stream overrides the cluster-wide OS
    images for the pool with the OS and Extensions associated to stream.
    When omitted, the pool uses the cluster-wide default OS images.
master nodeSelector={"node-role.kubernetes.io/master":""}
worker nodeSelector={"node-role.kubernetes.io/worker":""}
```

The field description states that a named stream "overrides the cluster-wide OS images for the pool" and that omitting it makes the pool use the cluster default. A pool is set by a manifest of this form, which this tutorial shows and does not apply:

```yaml
apiVersion: machineconfiguration.openshift.io/v1
kind: MachineConfigPool
metadata:
  name: worker
spec:
  osImageStream:
    name: rhel-9
```

Red Hat's documented route from RHCOS 9 to RHCOS 10 changes the cluster default instead, with `oc patch osimagestream cluster --type merge -p '{"spec":{"defaultStream":"rhel-10"}}'`. All nodes of a standalone cluster must end on the same stream. Running RHCOS 9 and RHCOS 10 side by side is available only for node pools of hosted control planes ([Updating the cluster to RHCOS 10.x, openshift-docs source](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/mco-image-streams-updating.adoc)).

<!-- ev: pool-stream-field -->
<!-- ev: single-stream -->

## Next steps

This tutorial made no change to the cluster. The debug pods removed themselves when each command finished, so no clean-up is needed. To remove the shell variable, run `unset NODE`.

- Read the OpenShift 5.0 release note on a known issue with the RHEL 10 stream: throughput of messages under 4 KB is about 30 to 50 percent lower than on RHEL 9 ([OCPBUGS-128611](https://redhat.atlassian.net/browse/OCPBUGS-128611)).
- Read how to move a hosted control plane node pool between streams: [Dual-stream RHCOS support for node pools, openshift-docs source](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/hcp-dual-stream-about.adoc).

## Where these come from

- OpenShift 5.0 release notes, RHCOS (openshift-docs source): [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/rn-ocp-release-notes-new-features.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/rn-ocp-release-notes-new-features.adoc)
- OpenShift 5.0 release notes, known issues (openshift-docs source): [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/rn-ocp-release-notes-known-issues.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/rn-ocp-release-notes-known-issues.adoc)
- Updating the cluster to RHCOS 10.x (openshift-docs source): [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/mco-image-streams-updating.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/mco-image-streams-updating.adoc)
- Dual-stream RHCOS support for node pools (openshift-docs source): [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/hcp-dual-stream-about.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/hcp-dual-stream-about.adoc)
- Installing packages to a Toolbx container in RHCOS 10.x (openshift-docs source): [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/support-installing-packages-to-a-toolbox-container.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/support-installing-packages-to-a-toolbox-container.adoc)
- OCPBUGS-128611: [https://redhat.atlassian.net/browse/OCPBUGS-128611](https://redhat.atlassian.net/browse/OCPBUGS-128611)
