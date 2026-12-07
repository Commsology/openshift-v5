# Require signed operator images with OLM v1 in OpenShift 5

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Require a valid sigstore signature on an operator's images before OLM v1 installs it in OpenShift 5.0, see an install refused, then see it succeed.

Time: 30 minutes

No step in this tutorial reboots the node. Steps 3 and 5 change a cluster-wide image policy, which makes the Machine Config Operator rewrite two files on the node and reload CRI-O. The tutorial checks that the node's boot ID does not change.

By the end of this tutorial you will have:

- the default image signature policy of a node, and which images it enforces;
- the bundle and operator image repositories of a package in an OLM v1 catalog;
- a `ClusterImagePolicy` that requires a sigstore signature for those repositories;
- the status of a `ClusterExtension` that OLM v1 refused because of the signature policy;
- the same operator installed after the policy names the right key;
- the reason a namespaced `ImagePolicy` does not change what OLM v1 accepts;
- a clean-up that removes the policy and the operator, with the node's boot ID unchanged.

![Inside your cluster, the ClusterImagePolicy olmv1-demo is turned by the Machine Config Operator into the policy.json file on the node. The operator-controller reads that file. The ClusterExtension node-maintenance asks the operator-controller to install the Node Maintenance Operator in the namespace openshift-workload-availability. The operator-controller pulls the bundle from registry.redhat.io, outside the cluster.](images/olm-v1-signatures.drawio.svg)

[Download the diagram](images/olm-v1-signatures.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels are already there.

1. The `ClusterImagePolicy` `olmv1-demo` requires a sigstore signature for the bundle and operator repositories.
2. The `ClusterExtension` `node-maintenance` asks OLM v1 to install Node Maintenance Operator.
3. The operator runs in the namespace `openshift-workload-availability` once the signature matches the policy.

## Terms used in this page

- **OLM v1**: Operator Lifecycle Manager version 1. It installs operators from catalogs with two resources, `ClusterCatalog` and `ClusterExtension`.
- **ClusterCatalog**: a catalog of operators, read from a catalog image such as `registry.redhat.io/redhat/redhat-operator-index:v5.0`.
- **ClusterExtension**: a request to install one package from a catalog. OLM v1 pulls the package's bundle image, then creates the operator.
- **Bundle image**: the image that holds an operator's manifests. OLM v1 unpacks it. The operator's own image is a different image.
- **Sigstore signature**: a signature that Cosign stores in the same registry as the image, in an extra tag that ends in `.sig`.
- **ClusterImagePolicy**: a cluster-wide rule that names image repositories (scopes) and the key that must have signed them.
- **ImagePolicy**: the same rule, limited to one namespace.
- **Machine Config Operator**: the operator that writes node configuration files. It turns image policies into `/etc/containers/policy.json` and `/etc/containers/registries.d/sigstore-registries.yaml`.
- **Boot ID**: a value the kernel creates at each boot. It changes only when the node restarts.

## Before you begin

You need:

- A cluster running OpenShift 5.0 with the default Red Hat catalogs, and `oc` logged in as a cluster administrator.
- Outbound access from the cluster to `registry.redhat.io` and `registry.access.redhat.com`.
- `jq`, `openssl` and `envsubst` on your workstation.
- The files for this tutorial, in the folder `tutorials/olm-v1-signatures`. Download them from this page as [openshift-v5-olm-v1-signatures.tar.gz](../../openshift-v5-olm-v1-signatures.tar.gz). Unpack it and run the commands from the folder it makes.

The cluster must have no `ClusterExtension` named `node-maintenance` and no namespace `openshift-workload-availability`.

Run the commands from this folder, `tutorials/olm-v1-signatures`, in one terminal. Later steps use variables from earlier steps.

## Where OLM v1 checks signatures

OLM v1 checks signatures itself, inside two of its own controllers, not through a webhook or through CRI-O. `operator-controller` pulls the bundle image of each `ClusterExtension`, and `catalogd` pulls each catalog image. Both pull with the containers/image library and load the policy from `/etc/containers/policy.json` on the node, which each pod mounts from the host. If that file cannot be loaded, the controllers accept every image. <!-- ev: olm-pull-policy -->

The Machine Config Operator writes that file from `ClusterImagePolicy` resources. CRI-O reads the same file when it pulls the operator's own image for a pod. A `ClusterImagePolicy` therefore governs both the bundle (checked by OLM v1) and the operator image (checked by CRI-O). <!-- ev: mco-writes-policy -->

A namespaced `ImagePolicy` is written to `/etc/crio/policies/<namespace>.json`. CRI-O reads that file for pods in the namespace. OLM v1 does not read it, so only a `ClusterImagePolicy` changes what OLM v1 accepts. <!-- ev: imagepolicy-not-olm -->

## Step 1: Look at the catalogs and the default policy

List the catalogs, the installed extensions and the image policies. Then read the policy file on the node that the OLM v1 controllers use.

```sh
oc get clustercatalog
oc get clusterextension
oc get clusterimagepolicy
NODE=$(oc get node -o jsonpath='{.items[0].metadata.name}')
oc debug node/$NODE -q -- chroot /host cat /etc/containers/policy.json | jq -c '{default: .default[0].type, docker_scopes: (.transports.docker | keys)}'
oc get deployment operator-controller-controller-manager -n openshift-operator-controller -o json | jq -r '.spec.template.spec.volumes[] | select(.name=="etc-containers") | .hostPath.path'
```

```text
NAME                            LASTUNPACKED   SERVING   AGE
openshift-certified-operators   15h            True      21h
openshift-community-operators   10m            True      21h
openshift-redhat-operators      90m            True      21h
No resources found
NAME        AGE
openshift   21h
{"default":"insecureAcceptAnything","docker_scopes":["quay.io/openshift-release-dev/ocp-release","quay.io/openshift-release-dev/ocp-v4.0-art-dev","quay.io/openshift-release-dev/ocp-v5.0-art-dev"]}
/etc/containers
```

Look at the output. Three catalogs are `SERVING`, and no `ClusterExtension` exists. One `ClusterImagePolicy`, `openshift`, exists. The node's `default` rule is `insecureAcceptAnything`, and the only scopes with a signature rule are three `quay.io/openshift-release-dev` repositories. No `registry.redhat.io` repository has a rule, so the default policy does not require a signature on operator bundles or operator images. The last command shows that the operator-controller pod mounts `/etc/containers` from the node. <!-- ev: default-policy -->

## Step 2: Find the operator and its image repositories

The tutorial installs Node Maintenance Operator, a small Red Hat operator that supports the `AllNamespaces` install mode. Download the Red Hat catalog through the in-cluster catalog service, then read the channel and the image repositories.

```sh
export OLM_WORK=$(mktemp -d)
oc get --raw /api/v1/namespaces/openshift-catalogd/services/https:catalogd-service:443/proxy/catalogs/openshift-redhat-operators/api/v1/all > "$OLM_WORK/catalog.json"
jq -c 'select(.schema=="olm.channel" and .package=="node-maintenance-operator" and .name=="stable") | {channel: .name, latest: .entries[-1].name}' "$OLM_WORK/catalog.json"
jq -r 'select(.schema=="olm.bundle" and .package=="node-maintenance-operator") | .relatedImages[].image' "$OLM_WORK/catalog.json" | sed 's/@.*//' | sort -u
```

```text
{"channel":"stable","latest":"node-maintenance-operator.v5.8.0"}
registry.redhat.io/workload-availability/node-maintenance-operator-bundle
registry.redhat.io/workload-availability/node-maintenance-rhel9-operator
```

Look at the output. The channel `stable` has a latest entry, and two repositories are listed: `node-maintenance-operator-bundle` is the bundle image, and `node-maintenance-rhel9-operator` is the operator image. `01-policy.yaml` names both as scopes. <!-- ev: catalog-images -->

## Step 3: Require a signature that no image has

Create a `ClusterImagePolicy` for the two repositories with a public key that signed nothing. The command makes a new P-256 key pair, keeps only the public half in `POLICY_KEY`, and discards the private half. `MatchRepository` accepts a signature whose image identity is in the same repository as the pulled image, whatever its tag. Red Hat's signatures name the image as `registry.redhat.io/<repository>:<tag>`, while the bundle is pulled by digest, so the default `MatchRepoDigestOrExact` does not fit. A `RemapIdentity` to `registry.access.redhat.com` is rejected for these images. <!-- ev: match-repository -->

Record the node's boot ID first, then apply the policy and wait until the node file holds it. While the `until` loop waits, each check that does not yet find the policy prints `error: non-zero exit code from debug container`; that is expected.

```sh
BOOT_ID=$(oc get node $NODE -o jsonpath='{.status.nodeInfo.bootID}')
export POLICY_KEY=$(openssl ecparam -name prime256v1 -genkey -noout 2>/dev/null | openssl ec -pubout 2>/dev/null | base64 | tr -d '\n')
envsubst < 01-policy.yaml | oc apply -f -
until oc debug node/$NODE -q -- chroot /host grep -q node-maintenance-operator-bundle /etc/containers/policy.json; do sleep 5; done
oc wait mcp/master --for=condition=Updated=True --timeout=300s
oc debug node/$NODE -q -- chroot /host cat /etc/containers/policy.json | jq -c '.transports.docker["registry.redhat.io/workload-availability/node-maintenance-operator-bundle"][0] | {type, signedIdentity}'
oc debug node/$NODE -q -- chroot /host grep -A1 node-maintenance-operator-bundle /etc/containers/registries.d/sigstore-registries.yaml
oc get node $NODE -o jsonpath='{.status.nodeInfo.bootID}{"\n"}'; echo "$BOOT_ID"
oc get mcp master
```

```text
machineconfigpool.machineconfiguration.openshift.io/master condition met
{"type":"sigstoreSigned","signedIdentity":{"type":"matchRepository"}}
  registry.redhat.io/workload-availability/node-maintenance-operator-bundle:
    use-sigstore-attachments: true
0650b4af-2ec6-443c-b2da-a3799c70254d
0650b4af-2ec6-443c-b2da-a3799c70254d
NAME     CONFIG                                             UPDATED   UPDATING   DEGRADED   MACHINECOUNT   READYMACHINECOUNT   UPDATEDMACHINECOUNT   DEGRADEDMACHINECOUNT   AGE
master   rendered-master-5df716aba63f24b4341a24b408c5cc37   True      False      False      1              1                   1                     0                      21h
```

Look at the output. The bundle repository now has a `sigstoreSigned` rule with the signed identity `matchRepository`, and `sigstore-registries.yaml` has `use-sigstore-attachments: true` for it. The pool `master` shows `UPDATED` as `True` and `UPDATING` as `False`, and the two boot IDs are the same, so the node did not reboot. The Machine Config Operator treats changes to `policy.json` and `registries.d` as a CRI-O reload, with no drain and no reboot. <!-- ev: policy-no-reboot -->

## Step 4: Install the operator and see the refusal

Create the namespace and the `ClusterExtension`. The operator-controller pulls the bundle image, finds no signature that matches the key in the policy, and refuses it.

```sh
oc apply -f 02-namespace.yaml
oc apply -f 03-extension.yaml
oc wait clusterextension/node-maintenance --for=jsonpath='{.status.conditions[?(@.type=="Progressing")].reason}'=Retrying --timeout=300s
oc get clusterextension node-maintenance -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.reason}: {.message}{"\n"}{end}'
oc get deployment -n openshift-workload-availability
oc get events -n openshift-workload-availability
```

```text
namespace/openshift-workload-availability created
clusterextension.olm.operatorframework.io/node-maintenance created
clusterextension.olm.operatorframework.io/node-maintenance condition met
Deprecated=False NotDeprecated: not deprecated
PackageDeprecated=False NotDeprecated: package not deprecated
ChannelDeprecated=False NotDeprecated: channel not deprecated
BundleDeprecated=Unknown Absent: no bundle installed yet
Progressing=True Retrying: error for resolved bundle "node-maintenance-operator.v5.8.0" with version "5.8.0": error copying image: Source image rejected: None of the signatures were accepted, reasons: cryptographic signature verification failed: ecdsa: Invalid IEEE_P1363 encoded bytes; (repeated five times)
Installed=False Failed: No bundle installed
No resources found in openshift-workload-availability namespace.
No resources found in openshift-workload-availability namespace.
```

Look at the conditions. `Progressing` is `True` with the reason `Retrying`, and its message names the bundle `node-maintenance-operator.v5.8.0` and says `Source image rejected: None of the signatures were accepted`. The bundle has five signatures, and each fails with `cryptographic signature verification failed`. `Installed` is `False` with the reason `Failed`, and the namespace has no deployment or event. The `ClusterExtension` stays in this state, and the controller retries with a growing delay. <!-- ev: refusal-status -->

## Step 5: Change the key to Red Hat's and install

Red Hat signs its images with the key that the default `openshift` policy already uses. Read that public key from the `openshift` policy, apply the same policy file with it, and wait until the node file holds the key and the pool is `Updated`. Then recreate the `ClusterExtension` so that OLM v1 pulls again at once.

```sh
export POLICY_KEY=$(oc get clusterimagepolicy openshift -o jsonpath='{.spec.policy.rootOfTrust.publicKey.keyData}')
envsubst < 01-policy.yaml | oc apply -f -
until [ "$(oc debug node/$NODE -q -- chroot /host cat /etc/containers/policy.json | jq -r '.transports.docker["registry.redhat.io/workload-availability/node-maintenance-operator-bundle"][0].keyData')" = "$POLICY_KEY" ]; do sleep 5; done
oc wait mcp/master --for=condition=Updated=True --timeout=300s
oc delete clusterextension node-maintenance
oc apply -f 03-extension.yaml
oc wait clusterextension/node-maintenance --for=condition=Installed --timeout=600s
oc get clusterextension node-maintenance
oc wait deployment --all -n openshift-workload-availability --for=condition=Available --timeout=300s
oc get pods -n openshift-workload-availability
```

```text
clusterimagepolicy.config.openshift.io/olmv1-demo configured
machineconfigpool.machineconfiguration.openshift.io/master condition met
clusterextension.olm.operatorframework.io "node-maintenance" deleted
clusterextension.olm.operatorframework.io/node-maintenance created
clusterextension.olm.operatorframework.io/node-maintenance condition met
NAME               INSTALLED BUNDLE                   VERSION   INSTALLED   PROGRESSING   AGE
node-maintenance   node-maintenance-operator.v5.8.0   5.8.0     True        True          4s
deployment.apps/node-maintenance-operator-controller-manager condition met
NAME                                                           READY   STATUS    RESTARTS   AGE
node-maintenance-operator-controller-manager-8f66bb869-9gn9x   1/1     Running   0          11s
```

Look at the output. The `ClusterExtension` shows `INSTALLED BUNDLE` as `node-maintenance-operator.v5.8.0` and `INSTALLED` as `True`, the deployment becomes `Available`, and the operator pod is `Running`. `PROGRESSING` also shows `True`. The extension reaches `Installed` a few seconds after it is created, and the pod took between 10 seconds and a minute more to start. The bundle repository is the one OLM v1 refused in step 4, so the key is what changed the result. <!-- ev: pass-install -->

## Step 6: Check the installed bundle and the policy on the node

Read the installed bundle from the extension's status, the policy scopes on the node, and the boot ID.

```sh
oc get clusterextension node-maintenance -o jsonpath='{.status.install.bundle}{"\n"}'
oc debug node/$NODE -q -- chroot /host cat /etc/containers/policy.json | jq -c '.transports.docker | keys | map(select(startswith("registry.redhat.io")))'
oc get node $NODE -o jsonpath='{.status.nodeInfo.bootID}{"\n"}'; echo "$BOOT_ID"
```

```text
{"name":"node-maintenance-operator.v5.8.0","version":"5.8.0"}
["registry.redhat.io/workload-availability/node-maintenance-operator-bundle","registry.redhat.io/workload-availability/node-maintenance-rhel9-operator"]
0650b4af-2ec6-443c-b2da-a3799c70254d
0650b4af-2ec6-443c-b2da-a3799c70254d
```

Look at the output. The status names the installed bundle and its version. The node's policy lists the two `registry.redhat.io` scopes from `01-policy.yaml`. The boot IDs are still the same. CRI-O at its default log level does not log its policy decisions, so its journal does not show the operator image check. <!-- ev: bundle-status -->

## Clean-up

Delete the extension, the namespace and the policy. Wait until the node file no longer holds the scope, then check that nothing is left and that the node did not reboot.

```sh
oc delete clusterextension node-maintenance
oc delete -f 02-namespace.yaml
oc delete clusterimagepolicy olmv1-demo
until ! oc debug node/$NODE -q -- chroot /host grep -q node-maintenance-operator-bundle /etc/containers/policy.json; do sleep 5; done
oc wait mcp/master --for=condition=Updated=True --timeout=300s
oc get clusterextension; oc get ns openshift-workload-availability; oc get clusterimagepolicy
oc get crd -o name | grep -c medik8s
oc get node $NODE -o jsonpath='{.status.nodeInfo.bootID}{"\n"}'; echo "$BOOT_ID"
rm -rf "$OLM_WORK"
unset OLM_WORK NODE BOOT_ID POLICY_KEY
```

```text
clusterextension.olm.operatorframework.io "node-maintenance" deleted
namespace "openshift-workload-availability" deleted
clusterimagepolicy.config.openshift.io "olmv1-demo" deleted
machineconfigpool.machineconfiguration.openshift.io/master condition met
No resources found
Error from server (NotFound): namespaces "openshift-workload-availability" not found
NAME        AGE
openshift   21h
0
0650b4af-2ec6-443c-b2da-a3799c70254d
0650b4af-2ec6-443c-b2da-a3799c70254d
```

Look at the output. No `ClusterExtension` remains, the namespace is not found, only the `openshift` policy remains, the count of `medik8s` definitions is `0`, and the boot IDs match. Deleting a `ClusterExtension` removes the operator's resources and its custom resource definitions. <!-- ev: cleanup -->

## Next steps

- Sign your own images and verify them: the [sigstore section of the OpenShift 5.0 documentation](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/nodes/nodes-sigstore-using.adoc) covers public key, bring-your-own-PKI and Fulcio roots of trust.
- Mirror signatures with images for a disconnected cluster: [About signature mirroring](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/oc-mirror-signature-mirroring.adoc) says that oc-mirror plugin v2 mirrors signatures automatically.
- Read how the controllers pull images: [`pull.go` in operator-controller](https://github.com/operator-framework/operator-controller/blob/main/internal/shared/util/image/pull.go).

## Where these come from

- [Using sigstore to verify images (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/nodes/nodes-sigstore-using.adoc)
- [Create an image policy CR (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/nodes-sigstore-configure-image-policy.adoc)
- [About configuring sigstore support (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/nodes-sigstore-configure.adoc)
- [About signature mirroring (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/oc-mirror-signature-mirroring.adoc)
- [pull.go in operator-controller (upstream source)](https://github.com/operator-framework/operator-controller/blob/main/internal/shared/util/image/pull.go)
