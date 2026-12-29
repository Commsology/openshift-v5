# Install the IBM Cloud File Storage CSI driver on OpenShift

<!-- evidence: none -->

Install the IBM Cloud File Storage for VPC CSI driver on a self-managed OpenShift 5.0 cluster on a bare metal server, and create a file share from a PVC.

Time: 1 hour

This is part 1 of 2. Part 2, [Migrate a VM disk to IBM Cloud file storage](README.md), moves a VM disk onto the storage class that this page creates.

By the end of this tutorial you will have:

- a service ID with the narrow access that the driver needs, and an API key that is never printed;
- a node labelled so that the driver can find its instance ID, region and zone;
- a driver image built on the cluster and the driver installed with kustomize;
- a storage class `ibmc-vpc-file-vm` for dp2 file shares, and a `StorageProfile` that allows `ReadWriteMany`;
- a PVC that creates a share in IBM Cloud and a check that deleting the PVC removes the share.

![Four groups of objects. In IBM Cloud IAM, a service ID and API key. In the cluster namespace ibm-vpc-file-csi, an image build, a secret with two ConfigMaps, the driver pods and the storage class ibmc-vpc-file-vm. In the namespace file-csi-test, a pod that mounts a PVC. The PVC is served over NFS by a mount target and a 10 GiB file share in a subnet of an IBM Cloud VPC.](images/file-csi.drawio.svg)

[Download the diagram](images/file-csi.drawio.svg) to open and edit it in draw.io. Bold labels are created in this tutorial and grey labels are already on the cluster.

1. The service ID and its API key, created by the script in step 2.
2. The node, which carries the seven region, zone and instance labels from step 3.
3. The build and image stream that make the driver image (step 4).
4. The secret `storage-secret-store` and the two ConfigMaps that hold the driver's settings (step 5).
5. The driver pods, a controller and a node pod, deployed with kustomize (step 6).
6. The storage class `ibmc-vpc-file-vm` and its `StorageProfile` (step 7).
7. The pod `file-test`, which writes a file to the PVC (step 8).
8. The 10 GiB PVC `file-test` on `ibmc-vpc-file-vm` (step 8).
9. The mount target that the driver makes in the subnet for the share (step 8).
10. The 10 GiB dp2 file share that the driver creates in IBM Cloud (step 8).

## Terms used in this page

- **CSI driver**: Container Storage Interface driver. A driver that lets Kubernetes create and mount volumes on one kind of storage.
- **File Storage for VPC**: the IBM Cloud service that provides NFS file shares inside a VPC.
- **dp2 profile**: the File Storage for VPC profile for zonal shares. A dp2 share is 10 GiB or larger and has 100 to 96,000 IOPS.
- **Mount target**: the VPC network address that a share is mounted from. The driver makes one for each share, as a virtual network interface in a subnet.
- **Service ID**: an IBM Cloud IAM identity for a program, not a person. It has its own API keys and access policies.
- **StorageProfile**: a CDI resource that tells OpenShift Virtualization which access mode and volume mode a storage class supports.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator, and `ibmcloud` 2.48 or later with the `vpc-infrastructure` plugin, `jq`, `git`, `perl` and `envsubst` on your workstation.
- `ibmcloud` logged in to the account that holds the VPC of the cluster, targeting its region.
- Permission in that account to create a service ID and access policies.
- A resource group for the shares and their mount targets.

The steps use these placeholders. Replace each one once and keep the value.

- `<NODE_NAME>` is the name of the node in `oc get nodes`.
- `<SERVER_NAME>` is the name of the bare metal server that runs the node.
- `<VPC_NAME>` is the VPC that holds the server.
- `<SUBNET_NAME>` is the subnet in which the driver makes mount targets.
- `<SG_NAME>` is the security group of the node's network interface.
- `<RESOURCE_GROUP>` is the resource group for the shares and mount targets.
- `<REGION>` and `<ZONE>` are the region and zone of the VPC, for example `eu-de` and `eu-de-1`.
- `<SERVICE_ID>` is the name of the service ID. It is set as `SID` at the top of `csi/create-service-id.sh`.
- `<KEY_FILE>` is the path of the API key file. The script prints it on its `key saved to` line.

IBM does not support this driver on a self-managed cluster, and publishes no image for it. The managed add-on is only for IBM Kubernetes Service and Red Hat OpenShift on IBM Cloud, and the driver's repository asks for the image to be built by hand and for problems to be reported as GitHub issues. This page builds version 2.0.43 from the repository. The node and the share must be in the same zone, which a zonal dp2 share requires.

<!-- ev: self-managed-readme -->
<!-- ev: no-image -->

Run the commands from `tutorials/storage-class-migration`. Download the files for this tutorial from this page: [openshift-v5-storage-class-migration.tar.gz](../../../openshift-v5-storage-class-migration.tar.gz). Unpack it and run the commands from the folder it makes.

The test in step 8 creates one 10 GiB dp2 share at 100 IOPS. At list price a share of this size costs about USD 0.44 for 24 hours, and the tutorial removes it within the hour.

<!-- ev: price -->

## Step 1: Collect the IDs the driver needs

The driver needs the node's instance ID, the VPC ID, the ID of the subnet for mount targets, the ID of the security group of the node, and the resource group and account IDs. Read them into shell variables. Here the security group allows all traffic from its own members, which includes TCP port 2049 for NFS, and the node's network interface is in it.

```sh
export NODE=<NODE_NAME>
export SERVER_ID=$(ibmcloud is bare-metal-server <SERVER_NAME> --output json | jq -r .id)
export VPC_ID=$(ibmcloud is vpc <VPC_NAME> --output json | jq -r .id)
export SUBNET_ID=$(ibmcloud is subnet <SUBNET_NAME> --output json | jq -r .id)
export SG_ID=$(ibmcloud is security-group <SG_NAME> --output json | jq -r .id)
export SHARE_RG_ID=$(ibmcloud resource group <RESOURCE_GROUP> --output json | jq -r '.[0].id')
export ACCOUNT_ID=$(ibmcloud account show --output json | jq -r .account_id)
printf '%s\n' "$SERVER_ID" "$VPC_ID" "$SUBNET_ID" "$SG_ID" "$SHARE_RG_ID" | cut -c1-12
oc get csidriver
```

```text
02b7-ba7865b
r010-5bbc6f9
02b7-830ce0e
r010-188d0ed
e6c4b05343e5
NAME         ATTACHREQUIRED   PODINFOONMOUNT   STORAGECAPACITY   TOKENREQUESTS   REQUIRESREPUBLISH   MODES        AGE
topolvm.io   false            true             true              <unset>         false               Persistent   24h
```

Look at the output. The five IDs print their first 12 characters and none is empty. The only CSI driver listed is `topolvm.io`: the cluster has no file driver yet.

<!-- ev: cluster-no-file-driver -->

## Step 2: Create the service ID, its access and a key

Create a service ID with the narrowest access the driver needs. It gets the Editor role on VPC Infrastructure Services in your resource group, where the shares and their mount target interfaces are created. In the shared `Default` group it gets Editor only on the one subnet the mount targets use and on the node's security group, Operator on the VPC and Viewer on the bare metal server. It also gets Viewer on both resource groups. The script saves the API key to a file only you can read and never prints it. Read the script before you run it. Change `SID`, the resource group `openshift-v5-rg` (two places), the server name filter `sno-v5` and the key file name to your own.

```sh
bash csi/create-service-id.sh
```

```text
Service ID file-csi-sno-v5 is created successfully
...
key saved to ~/file-csi-sno-v5-key.json
Editor serviceName=is,subnetId=02b7-830ce0e2-...,accountId=...
Editor serviceName=is,securityGroupId=r010-188d0ed6-...,accountId=...
Editor serviceName=is,resourceGroupId=e6c4b05343e5...,accountId=...
Viewer serviceName=is,bareMetalServerId=02b7-ba7865bf-...,accountId=...
Viewer serviceName=is,vpcId=r010-5bbc6f99-...,accountId=...
Viewer resourceType=resource-group,resource=e6c4b05343e5...,accountId=...
Viewer resourceType=resource-group,resource=67eb9986b19a...,accountId=...
```

Look at the last seven lines: the service ID has seven policies, and only the three Editor policies and the VPC policy can change anything. This output was captured while the VPC role was still Viewer. With Viewer, the driver could not create a share, so the script now grants Operator, and your output shows `Operator` on the `vpcId` line.

## Step 3: Label the node

A node on a self-managed cluster has no provider ID, so the driver cannot read its instance ID, region or zone from the node. The driver reads them from node labels. The label `ibm-cloud.kubernetes.io/machine-type` set to `upi` makes the driver take the instance ID from the label `ibm-cloud.kubernetes.io/vpc-instance-id`.

```sh
oc label node "$NODE" --overwrite \
  failure-domain.beta.kubernetes.io/region=<REGION> \
  topology.kubernetes.io/region=<REGION> \
  failure-domain.beta.kubernetes.io/zone=<ZONE> \
  topology.kubernetes.io/zone=<ZONE> \
  ibm-cloud.kubernetes.io/vpc-instance-id="$SERVER_ID" \
  ibm-cloud.kubernetes.io/worker-id="$SERVER_ID" \
  ibm-cloud.kubernetes.io/machine-type=upi
oc get node "$NODE" --show-labels | tr ',' '\n' | grep -c -e 'ibm-cloud' -e 'failure-domain' -e 'topology.kubernetes.io'
```

```text
node/sno-v5-host1.sno-v5.ibmcloud.private labeled
7
```

Look at the count. It is `7`.

<!-- ev: node-labels -->

## Step 4: Build the driver image

Turn on the image registry, which is off on the cluster, and build the driver from source version 2.0.43. The registry keeps its data in a temporary volume, which is enough for one image. The build compiles the driver in a Go 1.26.10 image and copies it onto Ubuntu 24.04 with the NFS client packages. Turning on the registry makes the cluster roll out new API server revisions; on a single-node cluster the API was unavailable for about 8 minutes. The `oc adm wait-for-stable-cluster` line waits for that to finish; if a command still fails with `ServiceUnavailable`, run it again.

```sh
oc patch configs.imageregistry.operator.openshift.io cluster --type merge -p '{"spec":{"managementState":"Managed","replicas":1,"storage":{"emptyDir":{}}}}'
oc wait clusteroperator/image-registry --for=condition=Available=true --timeout=10m
oc adm wait-for-stable-cluster --minimum-stable-period=60s --timeout=20m
oc apply -f csi/00-namespace.yaml -f csi/02-build.yaml
oc start-build ibm-vpc-file-csi-driver -n ibm-vpc-file-csi --wait
oc get build -n ibm-vpc-file-csi
oc get imagestreamtag -n ibm-vpc-file-csi
```

```text
config.imageregistry.operator.openshift.io/cluster patched
clusteroperator.config.openshift.io/image-registry condition met
All clusteroperators became stable at 2026-11-12T18:32:17Z
...
All clusteroperators are stable
namespace/ibm-vpc-file-csi created
imagestream.image.openshift.io/ibm-vpc-file-csi-driver created
buildconfig.build.openshift.io/ibm-vpc-file-csi-driver created
build.build.openshift.io/ibm-vpc-file-csi-driver-1 started
NAME                        TYPE     FROM                     STATUS     STARTED         DURATION
ibm-vpc-file-csi-driver-1   Docker   Dockerfile,Git@6c93565   Complete   2 minutes ago   1m26s
NAME                              IMAGE REFERENCE                                                                                                                         UPDATED
ibm-vpc-file-csi-driver:v2.0.43   image-registry.openshift-image-registry.svc:5000/ibm-vpc-file-csi/ibm-vpc-file-csi-driver@sha256:0a0765f1...                              3 seconds ago
```

Look at the output. The build ends as `Complete` and the image stream tag `ibm-vpc-file-csi-driver:v2.0.43` exists.

## Step 5: Create the driver's secret and settings

The driver reads its IBM Cloud settings from a secret, and the VPC and cluster details from two ConfigMaps. Write the secret's file with the key read from the key file, create the secret from it, and delete the file. Nothing prints the key.

```sh
umask 077
cat > /tmp/slclient.toml <<EOF
[server]
debug_trace = false

[vpc]
iam_client_id = "bx"
iam_client_secret = "bx"
provider_type = "g2"
g2_token_exchange_endpoint_url = "https://iam.cloud.ibm.com"
g2_riaas_endpoint_url = "https://<REGION>.iaas.cloud.ibm.com"
g2_resource_group_id = "$SHARE_RG_ID"
g2_api_key = "$(jq -r .apikey <KEY_FILE>)"
EOF
oc create secret generic storage-secret-store -n ibm-vpc-file-csi --from-file=slclient.toml=/tmp/slclient.toml
rm /tmp/slclient.toml
oc create configmap ibm-cloud-provider-data -n ibm-vpc-file-csi --from-literal=vpc_id="$VPC_ID" --from-literal=vpc_subnet_ids="$SUBNET_ID"
oc create configmap cluster-info -n ibm-vpc-file-csi --from-literal=cluster-config.json="{\"cluster_id\":\"$(oc get nodes -l node-role.kubernetes.io/master -o jsonpath='{.items[0].metadata.name}')\",\"account_id\":\"$ACCOUNT_ID\"}"
oc apply -f csi/01-scc.yaml
```

```text
secret/storage-secret-store created
configmap/ibm-cloud-provider-data created
configmap/cluster-info created
securitycontextconstraints.security.openshift.io/ibm-vpc-file-scc created
```

Look at the output. The secret and the two ConfigMaps are created, and the security context constraint `ibm-vpc-file-scc` is created. It lets the driver's two service accounts run privileged and use host paths, which a CSI node driver needs.

## Step 6: Deploy the driver

Clone the driver repository at version 2.0.43 into `csi/driver` and add the two missing `---` document separators that its `setup-vpc-file-sa.yaml` lacks. Without them kustomize stops with `mapping key "kind" already defined`. The `csi/kustomization.yaml` file then builds the repository's manifests with the images from the registry and from `registry.k8s.io`, one controller replica, and without the repository's placeholder secret and ConfigMaps.

```sh
git clone --depth 1 --branch v2.0.43 https://github.com/IBM/ibm-vpc-file-csi-driver.git csi/driver
perl -0pi -e 's/\n\n(kind: ClusterRole)/\n---\n$1/g' csi/driver/deploy/kubernetes/manifests/setup-vpc-file-sa.yaml
oc kustomize csi | oc apply -f -
oc apply -f csi/02b-lease-rbac.yaml
oc rollout status deployment/ibm-vpc-file-csi-controller -n ibm-vpc-file-csi --timeout=10m
oc rollout status daemonset/ibm-vpc-file-csi-node -n ibm-vpc-file-csi --timeout=10m
oc get csidriver vpc.file.csi.ibm.io
```

```text
Cloning into 'csi/driver'...
...
serviceaccount/ibm-vpc-file-controller-sa created
serviceaccount/ibm-vpc-file-node-sa created
...
role.rbac.authorization.k8s.io/ibm-vpc-file-leader-election created
rolebinding.rbac.authorization.k8s.io/ibm-vpc-file-leader-election created
deployment.apps/ibm-vpc-file-csi-controller created
daemonset.apps/ibm-vpc-file-csi-node created
csidriver.storage.k8s.io/vpc.file.csi.ibm.io created
deployment "ibm-vpc-file-csi-controller" successfully rolled out
daemon set "ibm-vpc-file-csi-node" successfully rolled out
NAME                  ATTACHREQUIRED   PODINFOONMOUNT   STORAGECAPACITY   TOKENREQUESTS   REQUIRESREPUBLISH   MODES        AGE
vpc.file.csi.ibm.io   false            true             false             <unset>         false               Persistent   9s
```

The driver's own manifests at version 2.0.43 do not let the controller take its leader-election lease, so without `02b-lease-rbac.yaml` a PVC stays `Pending`. Look at the output. Both rollouts finish, and the CSI driver `vpc.file.csi.ibm.io` is listed.

<!-- ev: kustomize-separator -->

## Step 7: Create the storage class

Create a storage class for dp2 shares at 100 IOPS, the smallest size and speed the profile allows. The class names the subnet for mount targets, the security group of the node, the zone and the resource group. Its default security group in the driver's own classes is `kube-<cluster ID>`, which does not exist on this cluster. The class uses `Immediate` binding so that a share is created when a PVC is created.

CDI creates a `StorageProfile` for the new class. The profile does not know that NFS supports `ReadWriteMany`, so set it.

Before you apply it, change `region` and `zone` in `csi/03-storageclass.yaml` to your `<REGION>` and `<ZONE>`.

```sh
envsubst < csi/03-storageclass.yaml | oc apply -f -
for i in $(seq 1 30); do oc get storageprofile ibmc-vpc-file-vm >/dev/null 2>&1 && break; sleep 2; done
oc patch storageprofile ibmc-vpc-file-vm --type merge -p '{"spec":{"claimPropertySets":[{"accessModes":["ReadWriteMany"],"volumeMode":"Filesystem"}]}}'
oc get storageclass ibmc-vpc-file-vm
oc get storageprofile ibmc-vpc-file-vm -o jsonpath='{.status.claimPropertySets}{"\n"}'
```

```text
storageclass.storage.k8s.io/ibmc-vpc-file-vm created
storageprofile.cdi.kubevirt.io/ibmc-vpc-file-vm patched
NAME               PROVISIONER           RECLAIMPOLICY   VOLUMEBINDINGMODE   ALLOWVOLUMEEXPANSION   AGE
ibmc-vpc-file-vm   vpc.file.csi.ibm.io   Delete          Immediate           true                   2s
[{"accessModes":["ReadWriteMany"],"volumeMode":"Filesystem"}]
```

Look at the output. The class `ibmc-vpc-file-vm` uses the provisioner `vpc.file.csi.ibm.io`, and the profile lists `ReadWriteMany` with `Filesystem`.

## Step 8: Create a share from a PVC

Create a 10 GiB PVC and a pod that writes a file to it. The driver creates a share in your resource group and a mount target in your mount target subnet, and the node mounts it over NFS.

```sh
oc apply -f csi/04-test.yaml
oc wait pod/file-test -n file-csi-test --for=condition=Ready --timeout=10m
oc exec -n file-csi-test file-test -- cat /data/hello.txt
oc get pvc -n file-csi-test
ibmcloud is shares --resource-group-name <RESOURCE_GROUP>
```

```text
namespace/file-csi-test created
persistentvolumeclaim/file-test created
pod/file-test created
pod/file-test condition met
hello-from-vpc-file
NAME        STATUS   VOLUME                                     CAPACITY   ACCESS MODES   STORAGECLASS       VOLUMEATTRIBUTESCLASS   AGE
file-test   Bound    pvc-d7257d00-4776-4454-ab3e-9ab3943b105b   10Gi       RWX            ibmc-vpc-file-vm   <unset>                 78s
ID                                          Name                                       Lifecycle state   Zone      Profile   Size(GB)   Resource group    ...
r010-2361dd6a-...   pvc-d7257d00-4776-4454-ab3e-9ab3943b105b   stable            eu-de-1   dp2       10         openshift-v5-rg   ...
```

Look at the output. The pod prints `hello-from-vpc-file`. The PVC is `Bound` with `10Gi`, `RWX` and `ibmc-vpc-file-vm`. The share list shows one share of 10 GiB with profile `dp2` in `eu-de-1`.

## Clean-up

Delete the test namespace. The PVC's reclaim policy is `Delete`, so the driver deletes the share. Wait until the list is empty.

```sh
oc delete namespace file-csi-test --wait=true
for i in $(seq 1 60); do [ "$(ibmcloud is shares --resource-group-name <RESOURCE_GROUP> --output json | jq length)" = "0" ] && break; sleep 10; done
ibmcloud is shares --resource-group-name <RESOURCE_GROUP>
oc get pv | grep -c ibmc-vpc-file-vm
```

```text
namespace "file-csi-test" deleted
Listing shares in resource group openshift-v5-rg and region eu-de under account ROKS Virtualization as user ... 
No file shares found
0
```

Look at the output. The share list is empty and the count is `0`.

Part 2 uses the driver, the storage class, the labels and the service ID. When you have finished part 2, remove them. Delete the storage class and the driver, switch the registry off, remove the labels and delete the service ID, which deletes its policies and key. Then check that no share is left.

```sh
oc delete storageclass ibmc-vpc-file-vm
oc kustomize csi | oc delete -f - --ignore-not-found
oc delete -f csi/01-scc.yaml
oc delete namespace ibm-vpc-file-csi --wait=true
oc patch configs.imageregistry.operator.openshift.io cluster --type merge -p '{"spec":{"managementState":"Removed","storage":{"emptyDir":null}}}'
oc label node "$NODE" failure-domain.beta.kubernetes.io/region- topology.kubernetes.io/region- failure-domain.beta.kubernetes.io/zone- topology.kubernetes.io/zone- ibm-cloud.kubernetes.io/vpc-instance-id- ibm-cloud.kubernetes.io/worker-id- ibm-cloud.kubernetes.io/machine-type-
ibmcloud iam service-id-delete <SERVICE_ID> -f
rm -rf csi/driver
rm -f <KEY_FILE>
unset NODE SERVER_ID VPC_ID SUBNET_ID SG_ID SHARE_RG_ID ACCOUNT_ID
ibmcloud is shares --resource-group-name <RESOURCE_GROUP>
ibmcloud iam service-ids | grep -c <SERVICE_ID>
```

<!-- output: pending -->

Check that the share list is empty and that the count is `0`.

## Next steps

- Continue with [Migrate a VM disk to IBM Cloud file storage](README.md).
- Read [Storage class reference](https://cloud.ibm.com/docs/containers?topic=containers-storage-file-vpc-sc-ref) for the storage classes of the managed add-on, and [File Storage for VPC profiles](https://cloud.ibm.com/docs/vpc?topic=vpc-file-storage-profiles) for the dp2 limits.

## Where these come from

- [IBM Cloud File Storage for VPC CSI driver (source repository)](https://github.com/IBM/ibm-vpc-file-csi-driver)
- [Storage class reference (IBM Cloud Kubernetes Service)](https://cloud.ibm.com/docs/containers?topic=containers-storage-file-vpc-sc-ref)
- [File Storage for VPC profiles](https://cloud.ibm.com/docs/vpc?topic=vpc-file-storage-profiles)
