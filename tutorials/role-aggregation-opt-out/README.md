# Control who can create VMs with role aggregation opt-out

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Turn off role aggregation so the default `edit` role loses VM permissions in OpenShift Virtualization 5.0, then give one user VM rights through a binding.

Time: 30 minutes

By the end of this tutorial you will have:

- the answers of `oc auth can-i` for a user with the default `edit` role, before and after the change;
- role aggregation turned off for the virtualization roles with `roleAggregationStrategy`;
- VM rights granted to one user in one namespace with the `kubevirt.io:edit` cluster role;
- a clean-up that turns aggregation back on and checks that the cluster has the saved configuration.

![In the namespace rbac-demo, the service account vm-user has two role bindings: vm-user-edit to the default ClusterRole edit, and vm-user-kubevirt-edit to the ClusterRole kubevirt.io:edit. A dashed arrow shows kubevirt.io:edit aggregated into edit until the HyperConverged setting roleAggregationStrategy Manual sets its labels to false.](images/role-aggregation-opt-out.drawio.svg)

[Download the diagram](images/role-aggregation-opt-out.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed on this page; grey labels are already there.

1. The namespace `rbac-demo` holds the service account `vm-user` and the binding `vm-user-edit` to the default `edit` role.
2. The `HyperConverged` setting `roleAggregationStrategy: Manual` turns role aggregation off and sets the aggregation labels to `false`.
3. The binding `vm-user-kubevirt-edit` gives `vm-user` the `kubevirt.io:edit` cluster role in this namespace only.

## Terms used in this page

- **Role aggregation**: a Kubernetes feature where a cluster role that carries the label `rbac.authorization.k8s.io/aggregate-to-edit: "true"` is added to the default `edit` role. OpenShift Virtualization uses it so that a user with `edit` can create VMs.
- **Opt-out**: setting `roleAggregationStrategy` to `Manual`. The three virtualization cluster roles keep their rules but are no longer added to the default roles. This is a Technology Preview feature.
- **Service account**: an identity for software in a namespace. It stands in for a user here, because it needs no login.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- No other users on the cluster who rely on `edit` for VMs. The opt-out removes their VM rights at once.

Run the commands from `tutorials/role-aggregation-opt-out`. Download the files for this tutorial from this page: [openshift-v5-role-aggregation-opt-out.tar.gz](../../openshift-v5-role-aggregation-opt-out.tar.gz). Unpack it and run the commands from the folder it makes. No VM is created. The tutorial checks rights only.

## Step 1: Save the configuration and read the labels

Save the current `HyperConverged` spec so that clean-up can check the cluster went back to it. Then read the aggregation labels on the three virtualization cluster roles.

```sh
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec}' > /tmp/hco-spec-before.json
for r in admin edit view; do
  oc get clusterrole kubevirt.io:$r -o jsonpath="{.metadata.name} aggregate-to-$r={.metadata.labels.rbac\.authorization\.k8s\.io/aggregate-to-$r}{\"\n\"}"
done
```

```text
kubevirt.io:admin aggregate-to-admin=true
kubevirt.io:edit aggregate-to-edit=true
kubevirt.io:view aggregate-to-view=true
```

Look at the output. Each role has its label set to `true`: all three are added to the default roles.

## Step 2: Create a user with the default edit role

Apply a manifest that creates the namespace `rbac-demo`, a service account `vm-user` and a binding that gives it the default `edit` role in that namespace.

```sh
oc apply -f 01-namespace.yaml
```

```text
namespace/rbac-demo created
serviceaccount/vm-user created
rolebinding.rbac.authorization.k8s.io/vm-user-edit created
```

## Step 3: Check what the user can do

Ask the cluster what `vm-user` can do. Define a helper that runs the three checks, so you can run them again later. The third check, creating a config map, is a control: it has nothing to do with VMs.

```sh
SA=system:serviceaccount:rbac-demo:vm-user
vmcheck() {
  for q in "create virtualmachines.kubevirt.io" "update virtualmachines/start.subresources.kubevirt.io" "create configmaps"; do
    printf '%-62s %s\n' "$q" "$(oc auth can-i "${q%% *}" "${q#* }" -n rbac-demo --as=$SA)"
  done
}
vmcheck
```

```text
create virtualmachines.kubevirt.io                             yes
update virtualmachines/start.subresources.kubevirt.io          yes
create configmaps                                              yes
```

Look at the output. All three answers are `yes`. The `edit` role carries the VM rights, because the virtualization roles are aggregated into it.

## Step 4: Turn role aggregation off

Set `roleAggregationStrategy` to `Manual`. The operator copies the setting to KubeVirt and turns on the `OptOutRoleAggregation` feature gate by itself. Do not edit the KubeVirt resource. Then read the setting, the gate, the labels and the cluster conditions.

```sh
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type merge --patch-file 04-hco-manual.yaml
until [ "$(oc get clusterrole kubevirt.io:edit -o jsonpath='{.metadata.labels.rbac\.authorization\.k8s\.io/aggregate-to-edit}')" = false ]; do sleep 3; done
oc get kubevirt kubevirt-kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.configuration.roleAggregationStrategy}{"\n"}{.spec.configuration.developerConfiguration.featureGates}{"\n"}'
for r in admin edit view; do
  oc get clusterrole kubevirt.io:$r -o jsonpath="{.metadata.name} aggregate-to-$r={.metadata.labels.rbac\.authorization\.k8s\.io/aggregate-to-$r}{\"\n\"}"
done
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{range .status.conditions[*]}{.type}={.status}{"\n"}{end}'
```

```text
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
Manual
["CPUManager","DecentralizedLiveMigration","DeclarativeHotplugVolumes","ExternalNetResourceInjection","HostDevices","HypervStrictCheck","KubevirtSeccompProfile","OptOutRoleAggregation","RebootPolicy","Snapshot","Template"]
kubevirt.io:admin aggregate-to-admin=false
kubevirt.io:edit aggregate-to-edit=false
kubevirt.io:view aggregate-to-view=false
ReconcileComplete=True
Available=False
Progressing=True
Degraded=True
Upgradeable=False
VirtNetworkResourcesInjectorReady=True
```

<!-- ev: labels-false -->
<!-- ev: taint-none -->

Look at the output. The KubeVirt resource shows `Manual`, and its feature gate list includes `OptOutRoleAggregation`. The three labels are `false`, and so are the aggregation labels on the seven `virt-template-*` roles; the CDI roles are unchanged, so `create datavolumes` stays allowed. The conditions list has no `TaintedConfiguration` entry. While KubeVirt rolls out the changed feature gate, the HyperConverged briefly reports `Available=False`, `Degraded=True` and `Upgradeable=False`; it was healthy again within about a minute, and the same dip happens at clean-up.

## Step 5: Check again

Run the same three checks. The loop waits for the first answer to change, in case the cluster has not yet rebuilt the `edit` role.

```sh
until [ "$(oc auth can-i create virtualmachines.kubevirt.io -n rbac-demo --as=$SA)" = no ]; do sleep 3; done
vmcheck
oc auth can-i create datavolumes.cdi.kubevirt.io -n rbac-demo --as=$SA
```

```text
create virtualmachines.kubevirt.io                             no
update virtualmachines/start.subresources.kubevirt.io          no
create configmaps                                              yes
yes
```

<!-- ev: rights-before-after -->

Look at the output. The VM checks now say `no` and the config map check still says `yes`: `vm-user` kept its other `edit` rights and lost only the VM rights. The last line says `yes`: the volume rights of the storage component were not removed.

## Step 6: Grant VM rights on purpose

Bind the `kubevirt.io:edit` cluster role to `vm-user` in `rbac-demo` only, and run the checks again.

```sh
oc apply -f 06-vm-edit-binding.yaml
until [ "$(oc auth can-i create virtualmachines.kubevirt.io -n rbac-demo --as=$SA)" = yes ]; do sleep 3; done
vmcheck
oc auth can-i create virtualmachines.kubevirt.io -n default --as=$SA
```

```text
create virtualmachines.kubevirt.io                             yes
update virtualmachines/start.subresources.kubevirt.io          yes
create configmaps                                              yes
no
```

Look at the output. The VM checks say `yes` again. The last line says `no`: the binding covers only `rbac-demo`. Use `kubevirt.io:admin` or `kubevirt.io:view` in the same way for other users, and a cluster role binding to grant the right in every namespace.

## Clean-up

Delete the namespace, remove the setting and check that the cluster has the configuration saved in step 1. The merge patch with `null` removes the field, so the operator also removes the feature gate.

```sh
oc delete namespace rbac-demo --wait=true
unset SA
unset -f vmcheck
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type merge --patch-file 07-hco-default.yaml
until [ "$(oc get clusterrole kubevirt.io:edit -o jsonpath='{.metadata.labels.rbac\.authorization\.k8s\.io/aggregate-to-edit}')" = true ]; do sleep 3; done
for r in admin edit view; do
  oc get clusterrole kubevirt.io:$r -o jsonpath="{.metadata.name} aggregate-to-$r={.metadata.labels.rbac\.authorization\.k8s\.io/aggregate-to-$r}{\"\n\"}"
done
oc get kubevirt kubevirt-kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.configuration.developerConfiguration.featureGates}{"\n"}'
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec}' | diff - /tmp/hco-spec-before.json && echo "HyperConverged spec matches"
rm -f /tmp/hco-spec-before.json
```

```text
namespace "rbac-demo" deleted
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
kubevirt.io:admin aggregate-to-admin=true
kubevirt.io:edit aggregate-to-edit=true
kubevirt.io:view aggregate-to-view=true
["CPUManager","DecentralizedLiveMigration","DeclarativeHotplugVolumes","ExternalNetResourceInjection","HostDevices","HypervStrictCheck","KubevirtSeccompProfile","RebootPolicy","Snapshot","Template"]
HyperConverged spec matches
```

Look at the output. The three labels are `true` again, the feature gate list no longer includes `OptOutRoleAggregation`, and the message `HyperConverged spec matches` appears.

## Next steps

- Read [Role aggregation](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-about-role-aggregation.adoc) in the OpenShift Virtualization 5.0 documentation source, which lists the values and the effect on users.
- Read the [HyperConverged cluster configuration](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/docs/cluster-configuration.md) for the field in the operator's own words.

## Where these come from

- [Role aggregation (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-about-role-aggregation.adoc)
- [Configuring role aggregation from the CLI (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-configuring-role-aggregation-cli.adoc)
- [HyperConverged cluster configuration (KubeVirt hyperconverged-cluster-operator)](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/docs/cluster-configuration.md)
- [hyperconverged_controller.go (KubeVirt hyperconverged-cluster-operator source)](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/controllers/hyperconverged/hyperconverged_controller.go)
