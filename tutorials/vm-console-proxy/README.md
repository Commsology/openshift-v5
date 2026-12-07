# Give console access to one VM with the VM console proxy

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Turn on the VM console proxy in OpenShift Virtualization 5.0, request a 10-minute VNC token for one VM, connect with it, and check that another VM is refused.

Time: 30 minutes

By the end of this tutorial you will have:

- the VM console proxy turned on and off with the `deployVmConsoleProxy` setting;
- an account that may request a VNC token for one VM only;
- a token that expires in 10 minutes, requested without printing it;
- the VNC console of that VM opened with the token;
- proof that the token and the account are refused for another VM;
- a `HyperConverged` spec returned to what it was.

![A requester that uses the console-user token asks the vm-console-proxy in the namespace openshift-cnv for a VNC token. With the VNC token, virtctl vnc connects through the cluster API. The proxy creates the account demo-vnc-access, and the account console-user may ask for a token for the VM demo. The cluster API allows the connection to the VM demo and refuses it for the VM other with 403. Both VMs are in the namespace console-proxy-demo, with the account console-user and the account demo-vnc-access that the proxy creates.](images/vm-console-proxy.drawio.svg)

[Download the diagram](images/vm-console-proxy.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The `vm-console-proxy` deployment and the `v1.token.kubevirt.io` API service appear when `deployVmConsoleProxy` is `true` (steps 1 and 2).
2. The service account `console-user` and the role `vnc-demo-only` let one account ask for a token for the VM `demo` only (step 4).
3. The service account `demo-vnc-access` is created by the proxy and owns the token (step 5).
4. The VM `demo`, whose VNC console the token opens (steps 3 and 6).
5. The VM `other`, which is refused with HTTP 403 (steps 6 and 7).

## Terms used in this page

- **VM console proxy**: the component that `deployVmConsoleProxy` turns on. It does not carry VNC traffic. It is an API extension that issues tokens for VNC access to a VM ([vm-console-proxy README](https://github.com/kubevirt/vm-console-proxy/blob/main/README.md)).
- **VNC token**: a service account token that is valid for the VNC console of one VM. The proxy creates the service account `<vm>-vnc-access` in the VM's namespace.
- **Aggregated API**: an API that the Kubernetes API server forwards to another service. The proxy registers `token.kubevirt.io` this way.
- **SSP operator**: the Scheduling, Scale, and Performance operator. It deploys the proxy when the setting is on ([HyperConverged cluster configuration](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/docs/cluster-configuration.md)).

## Before you begin

You need:

- `oc` logged in to the cluster as a cluster administrator.
- `virtctl` 1.9 or later on your workstation. If `virtctl version --client` fails, download it from the cluster: in the console, select the question mark icon, then **Command line tools**, then the `virtctl` link for your system.
- `python3`, `base64`, `curl` and `openssl` on your workstation.
- Network access to the cluster API.
- About 60 GiB of free space in the storage that backs the VM disks. Volumes are thin, so most of it stays unused.

The VM console proxy issues tokens. It does not carry VNC traffic: the VNC stream still goes through the cluster API, so the proxy changes who can get a token, not the path of the connection.

Run the commands from `tutorials/vm-console-proxy`. Download the files for this tutorial from this page: [openshift-v5-vm-console-proxy.tar.gz](../../openshift-v5-vm-console-proxy.tar.gz). Unpack it and run the commands from the folder it makes.

## Step 1: Turn on the VM console proxy

Save the current `HyperConverged` spec so that clean-up can check the cluster went back to it. Then set `deployVmConsoleProxy` to `true`.

```sh
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec}' > /tmp/hco-spec-before.json
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type merge --patch-file 01-hco-enable.yaml
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec.deployment.deployVmConsoleProxy}{"\n"}'
```

```text
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
true
```

Look at the last line. It reads `true`. For under a minute after the change, the `HyperConverged` resource reported `Available=False`, `Degraded=True` and `Upgradeable=False`. It was healthy again about 20 seconds after the proxy deployment was ready, and no `TaintedConfiguration` condition appeared.

## Step 2: Check what the proxy added

Wait for the proxy deployment and the API it registers. Then list the routes in `openshift-cnv`.

```sh
until oc get deploy vm-console-proxy -n openshift-cnv >/dev/null 2>&1; do sleep 5; done
oc wait deploy/vm-console-proxy -n openshift-cnv --for=condition=Available --timeout=5m
oc wait apiservice/v1.token.kubevirt.io --for=condition=Available --timeout=5m
oc get apiservice | grep token
oc get clusterrole token.kubevirt.io:generate
oc get routes -n openshift-cnv -o name
```

```text
deployment.apps/vm-console-proxy condition met
apiservice.apiregistration.k8s.io/v1.token.kubevirt.io condition met
v1.token.kubevirt.io                                 openshift-cnv/vm-console-proxy                               True        10s
NAME                         CREATED AT
token.kubevirt.io:generate   2026-11-12T16:29:18Z
route.route.openshift.io/cdi-uploadproxy
route.route.openshift.io/hyperconverged-cluster-cli-download
route.route.openshift.io/virt-exportproxy
```

Look at the output. The deployment `vm-console-proxy` runs in `openshift-cnv`, and the `APIService` `v1.token.kubevirt.io` is available. The route list has no route for the proxy: the SSP operator removes any route it once created for it ([reconcile.go](https://github.com/kubevirt/ssp-operator/blob/main/internal/operands/vm-console-proxy/reconcile.go)).

## Step 3: Create two VMs

Apply the manifest. It creates the namespace `console-proxy-demo` and two CentOS Stream 9 VMs, `demo` and `other`, each with a 30 GiB disk cloned from the `centos-stream9` golden image.

```sh
oc apply -f 02-vms.yaml
oc wait vm/demo vm/other -n console-proxy-demo --for=condition=Ready --timeout=15m
```

```text
namespace/console-proxy-demo created
virtualmachine.kubevirt.io/demo created
virtualmachine.kubevirt.io/other created
virtualmachine.kubevirt.io/demo condition met
virtualmachine.kubevirt.io/other condition met
```

## Step 4: Create an account that can get a token for `demo` only

Apply the manifest. It creates the service account `console-user` and two role bindings in `console-proxy-demo`:

- The `token.kubevirt.io:generate` cluster role, bound in this namespace only, lets the account call the token API. Red Hat documents this binding ([Grant permission to generate VNC console tokens](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-grant-token-generation-permission-VNC.adoc)).
- A role that allows `get` on `virtualmachineinstances/vnc` for the VM named `demo`. The proxy checks this right for the caller before it issues a token ([service.go](https://github.com/kubevirt/vm-console-proxy/blob/main/pkg/console/service/service.go)).

```sh
oc apply -f 03-rbac.yaml
oc get role,rolebinding -n console-proxy-demo
```

```text
serviceaccount/console-user created
role.rbac.authorization.k8s.io/vnc-demo-only created
rolebinding.rbac.authorization.k8s.io/vnc-demo-only created
rolebinding.rbac.authorization.k8s.io/token-generate created
NAME                                           CREATED AT
role.rbac.authorization.k8s.io/vnc-demo-only   2026-11-12T16:32:18Z

NAME                                                          ROLE                                     AGE
rolebinding.rbac.authorization.k8s.io/system:deployers        ClusterRole/system:deployer              2m18s
rolebinding.rbac.authorization.k8s.io/system:image-builders   ClusterRole/system:image-builder         2m18s
rolebinding.rbac.authorization.k8s.io/token-generate          ClusterRole/token.kubevirt.io:generate   0s
rolebinding.rbac.authorization.k8s.io/vnc-demo-only           Role/vnc-demo-only                       0s
```

## Step 5: Request a token without printing it

Set up a working folder with the cluster CA certificate, a function that builds a kubeconfig file for a token, and a short-lived token for `console-user`. Then ask the proxy for a VNC token for `demo` as that account.

```sh
export WORK=$(mktemp -d)
export API_SERVER=$(oc whoami --show-server)
oc config view --raw --minify -o jsonpath='{.clusters[0].cluster.certificate-authority-data}' | base64 -d > "$WORK/ca.crt"
mkkc() {
  KUBECONFIG="$2" oc config set-cluster vnc-demo --server="$API_SERVER" --certificate-authority="$WORK/ca.crt" --embed-certs=true >/dev/null
  KUBECONFIG="$2" oc config set-credentials demo --token="$1" >/dev/null
  KUBECONFIG="$2" oc config set-context demo --cluster=vnc-demo --user=demo >/dev/null
  KUBECONFIG="$2" oc config use-context demo >/dev/null
}
mkkc "$(oc create token console-user -n console-proxy-demo --duration=10m)" "$WORK/requester.kubeconfig"
oc --kubeconfig "$WORK/requester.kubeconfig" get --raw "/apis/token.kubevirt.io/v1/namespaces/console-proxy-demo/virtualmachines/demo/vnc?duration=10m" > "$WORK/response.json"
python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print("expires", d["expirationTimestamp"], "- token length", len(d["token"]))' "$WORK/response.json"
export VNC_TOKEN=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$WORK/response.json")
mkkc "$VNC_TOKEN" "$WORK/vnc.kubeconfig"
oc --kubeconfig "$WORK/vnc.kubeconfig" auth whoami
oc get serviceaccount,role,rolebinding -n console-proxy-demo | grep vnc-access
```

```text
expires 2026-11-12T16:42:20Z - token length 1285
ATTRIBUTE                                           VALUE
Username                                            system:serviceaccount:console-proxy-demo:demo-vnc-access
UID                                                 a0c43777-ef87-4f0b-a6fe-d84797feb308
Groups                                              [system:serviceaccounts system:serviceaccounts:console-proxy-demo system:authenticated]
Extra: authentication.kubernetes.io/credential-id   [JTI=796e5765-c0c6-4fe7-8513-d4f86c439f90]
serviceaccount/demo-vnc-access   1s
role.rbac.authorization.k8s.io/demo-vnc-access   2026-11-12T16:32:20Z
rolebinding.rbac.authorization.k8s.io/demo-vnc-access         Role/demo-vnc-access                     1s
```

Look at the output. The request reaches the aggregated API through the cluster API. The reply holds the token and its expiry, and only the expiry and the token length are printed. The minimum lifetime is 10 minutes ([API documentation](https://github.com/kubevirt/vm-console-proxy/blob/main/docs/api.md)). `auth whoami` shows the service account `demo-vnc-access`, which the proxy created and which the VM owns. The `grep` shows its role and role binding.

## Step 6: Connect to the console with the token

Start the `virtctl` VNC proxy for `demo` with the token's kubeconfig. It listens on a local port and opens the VNC websocket through the cluster API. Read the first bytes from that port: a VNC server starts with a version banner. The proxy exits by itself after that first connection, so the `kill` line that follows can print `no such process`; that is harmless. Then send a websocket upgrade request to the same endpoint and print the first line of the reply, once for `demo` and once for `other`. The request needs `--http1.1`, because a websocket upgrade does not work over HTTP/2.

```sh
virtctl vnc demo -n console-proxy-demo --proxy-only --port 5901 --kubeconfig "$WORK/vnc.kubeconfig" > "$WORK/vnc-proxy.log" 2>&1 &
VNC_PID=$!
sleep 5
cat "$WORK/vnc-proxy.log"
python3 -I -c 'import socket; print(socket.create_connection(("127.0.0.1", 5901), timeout=10).recv(12))'
kill $VNC_PID
for vm in demo other; do
  echo "vm=$vm"
  curl -s --http1.1 -o /dev/null -D - --max-time 5 --cacert "$WORK/ca.crt" \
    -H "Authorization: Bearer $VNC_TOKEN" -H "Connection: Upgrade" -H "Upgrade: websocket" \
    -H "Sec-WebSocket-Version: 13" -H "Sec-WebSocket-Key: $(openssl rand -base64 16)" \
    -H "Sec-WebSocket-Protocol: plain.kubevirt.io" \
    "$API_SERVER/apis/subresources.kubevirt.io/v1/namespaces/console-proxy-demo/virtualmachineinstances/$vm/vnc" | head -1
done
```

```text
{"port":5901}
{"component":"portforward","level":"info","msg":"connection timeout: 1m0s","pos":"vnc.go:158","timestamp":"2026-11-12T16:32:22.127670Z"}
b'RFB 003.008\n'
vm=demo
HTTP/1.1 101 Switching Protocols
vm=other
HTTP/1.1 403 Forbidden
```

Look at the output. The banner is `RFB 003.008`: the VM's VNC server answered through the proxy token. For `demo` the first line of the curl reply is `HTTP/1.1 101 Switching Protocols`, the websocket upgrade. For `other` it is `HTTP/1.1 403 Forbidden`. To use an interactive VNC viewer, start the `virtctl vnc` command again and point the viewer at `127.0.0.1:5901`; this was not tested.

`virtctl vnc screenshot` does not work with this token. It uses a separate API endpoint, `virtualmachineinstances/vnc/screenshot`, which the role that the proxy creates does not allow.

## Step 7: Show that `other` is refused

Ask for a token for `other` as `console-user`. Then use the token for `demo` on the VNC endpoint of `other` through `virtctl`.

```sh
oc --kubeconfig "$WORK/requester.kubeconfig" get --raw "/apis/token.kubevirt.io/v1/namespaces/console-proxy-demo/virtualmachines/other/vnc?duration=10m"
virtctl vnc other -n console-proxy-demo --proxy-only --kubeconfig "$WORK/vnc.kubeconfig"
```

```text
error: You must be logged in to the server (the server has asked for the client to provide credentials)
can't access VMI other: virtualmachineinstances.subresources.kubevirt.io "other" is forbidden: User "system:serviceaccount:console-proxy-demo:demo-vnc-access" cannot get resource "virtualmachineinstances/vnc" in API group "subresources.kubevirt.io" in the namespace "console-proxy-demo"
```

Look at the output. The token request for `other` is refused by the proxy with HTTP 401, which `oc` prints as "You must be logged in to the server". The `virtctl` command for `other` fails with a 403 message from the API: the service account `demo-vnc-access` cannot get `virtualmachineinstances/vnc` for `other`. The account has no right to the VNC endpoint of `other`, and the token's role names `demo` only.

## Clean-up

Run this step in the same terminal as the earlier steps, because it uses the variables and the shell function from step 5. Delete the namespace, which removes the VMs, the account and the service account that the proxy created. Remove the working folder, which holds the token kubeconfig files, and the variables. Turn the proxy off, then check that the `HyperConverged` spec is the one saved in step 1.

```sh
oc delete namespace console-proxy-demo --wait=true
rm -r "$WORK"
unset WORK API_SERVER VNC_TOKEN VNC_PID
unset -f mkkc
oc patch hco kubevirt-hyperconverged -n openshift-cnv --type merge --patch-file 09-hco-disable.yaml
oc get hco kubevirt-hyperconverged -n openshift-cnv -o jsonpath='{.spec}' | diff - /tmp/hco-spec-before.json && echo "HyperConverged spec matches"
until ! oc get deploy vm-console-proxy -n openshift-cnv >/dev/null 2>&1; do sleep 5; done
oc get apiservice | grep token
oc get clusterrole token.kubevirt.io:generate
rm -f /tmp/hco-spec-before.json
```

```text
namespace "console-proxy-demo" deleted
hyperconverged.hco.kubevirt.io/kubevirt-hyperconverged patched
HyperConverged spec matches
Error from server (NotFound): clusterroles.rbac.authorization.k8s.io "token.kubevirt.io:generate" not found
```

Look at the output. The `diff` prints nothing and the message `HyperConverged spec matches` appears. The deployment is gone, the `grep` finds no token API, and the cluster role is not found.

## Next steps

- Read [Connect to a virtual machine console](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virt-accessing-vm-consoles.adoc) for the serial console and the desktop viewer.
- Read the [VM console proxy API documentation](https://github.com/kubevirt/vm-console-proxy/blob/main/docs/api.md) for the token API and for revoking the tokens of a VM by deleting its `<vm>-vnc-access` service account.

## Where these come from

- Red Hat: Connect to a virtual machine console: [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virt-accessing-vm-consoles.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/virt/managing_vms/virt-accessing-vm-consoles.adoc)
- Red Hat: Grant permission to generate VNC console tokens: [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-grant-token-generation-permission-VNC.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/virt-grant-token-generation-permission-VNC.adoc)
- KubeVirt vm-console-proxy README: [https://github.com/kubevirt/vm-console-proxy/blob/main/README.md](https://github.com/kubevirt/vm-console-proxy/blob/main/README.md)
- KubeVirt vm-console-proxy API documentation: [https://github.com/kubevirt/vm-console-proxy/blob/main/docs/api.md](https://github.com/kubevirt/vm-console-proxy/blob/main/docs/api.md)
- KubeVirt vm-console-proxy: service.go: [https://github.com/kubevirt/vm-console-proxy/blob/main/pkg/console/service/service.go](https://github.com/kubevirt/vm-console-proxy/blob/main/pkg/console/service/service.go)
- KubeVirt HyperConverged cluster configuration: [https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/docs/cluster-configuration.md](https://github.com/kubevirt/hyperconverged-cluster-operator/blob/main/docs/cluster-configuration.md)
- KubeVirt SSP operator: reconcile.go for the proxy: [https://github.com/kubevirt/ssp-operator/blob/main/internal/operands/vm-console-proxy/reconcile.go](https://github.com/kubevirt/ssp-operator/blob/main/internal/operands/vm-console-proxy/reconcile.go)
