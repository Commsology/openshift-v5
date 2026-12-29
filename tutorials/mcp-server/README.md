# Connect Claude Code to the OpenShift 5 MCP server

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Run the OpenShift MCP server in your cluster, connect Claude Code with an identity that can read but not change, and see where each limit comes from.

Time: 40 minutes

By the end of this tutorial you will have:

- the Red Hat build of the OpenShift MCP server running in a namespace, with write tools off;
- a service account that holds only the `view` and `cluster-monitoring-view` cluster roles, and a short-lived token for it;
- the server's tool list and refusals, checked without an AI client;
- Claude Code connected to the server, with the token kept out of every file in this folder;
- pods, a virtual machine and an ingress route inspected with the `core`, `kubevirt` and `netedge` toolsets;
- a list of which refusals come from the server's settings and which come from cluster RBAC.

![Claude Code on your workstation sends HTTPS requests with a read-only bearer token to the route openshift-mcp-server in the namespace mcp-demo. The route re-encrypts the traffic to the openshift-mcp-server pod, which runs with read_only and token passthrough and sends the same token to the Kubernetes API, which checks RBAC on each call. The service account mcp-viewer, with the view and cluster-monitoring-view roles, is the identity of the token. A VM named mcp-demo-vm in the namespace is the workload that the client inspects.](images/mcp-server.drawio.svg)

[Download the diagram](images/mcp-server.drawio.svg) to open and edit it in draw.io.

Bold labels are created or changed in this tutorial. Grey labels were already there.

1. The service account `mcp-viewer` holds the `view` and `cluster-monitoring-view` cluster roles. It can read, and it cannot read secrets or change anything (step 2).
2. The server `openshift-mcp-server` runs with `read_only = true` and passes each caller's token to the Kubernetes API (step 3).
3. The route `openshift-mcp-server` exposes the server with a re-encrypt route (step 3).
4. The VM `mcp-demo-vm` is the workload that the client inspects (step 5).
5. Claude Code connects with the URL and a token minted for the service account (steps 4 and 6).

## Terms used in this page

- **MCP**: Model Context Protocol. An open protocol that lets an AI client call tools on a server.
- **MCP server**: a program that offers tools to an AI client. The OpenShift MCP server offers tools that read and change cluster resources.
- **Toolset**: a named group of tools. `core` covers pods, events and generic resources. `kubevirt` covers virtual machines. `netedge` covers ingress and DNS troubleshooting.
- **Read-only mode**: the setting `read_only = true`. The server then offers only tools that are marked as not changing anything.
- **Token passthrough**: the server sends the caller's bearer token to the Kubernetes API, so the cluster decides what each call may do.
- **Service account**: a non-human identity in a namespace. It holds the token the AI client uses.
- **`view` role**: the built-in cluster role that gives read access to most namespaced resources. It excludes secrets.

## Before you begin

You need:

- A cluster running OpenShift 5.0 with OpenShift Virtualization installed, and `oc` logged in as a cluster administrator. The administrator identity is used only to set up and remove the demo.
- A workstation that reaches the cluster's application routes. If your cluster is reachable only over a VPN, connect it first.
- Outbound access from the cluster to `registry.redhat.io`.
- A default storage class, and the `fedora` boot source in `openshift-virtualization-os-images`.
- Claude Code installed and signed in.
- `python3` and `envsubst` on your workstation.

Everything a tool returns goes to the model provider that your AI client uses. Do not run this against a cluster whose resource names or events must stay private from that provider.

Run the commands from this folder, `tutorials/mcp-server`. Download the files for this tutorial from this page: [openshift-v5-mcp-server.tar.gz](../../openshift-v5-mcp-server.tar.gz). Unpack it and run the commands from the folder it makes.

## How this page deploys the server

Red Hat's OpenShift 5.0 documentation installs the server with the MCP Lifecycle Operator, the MCP gateway and Red Hat OpenShift AI. The MCP server for Red Hat OpenShift is a Developer Preview feature, and the lifecycle operator is a Technology Preview feature. <!-- ev: rh-install-path -->

This page runs the same Red Hat image with plain manifests, so it does not need those operators. The Red Hat OpenShift Lightspeed operator runs this image the same way: the server has no role bindings of its own, and each call uses the token that the caller sends. <!-- ev: lightspeed-same-image -->

## Step 1: Find the server image

Create a folder for the files that hold secrets and read the image reference from the Lightspeed operator's catalog entry. The operator is not installed; the catalog entry only lists its images. Run the commands in this step once and keep the same terminal for the rest of the page.

```sh
export MCP_WORK=$(mktemp -d)
export MCP_IMAGE=$(oc get packagemanifest lightspeed-operator -n openshift-marketplace -o jsonpath='{.status.channels[?(@.name=="stable")].currentCSVDesc.relatedImages}' | tr ',' '\n' | tr -d '[]"' | grep openshift-mcp-server)
echo "$MCP_IMAGE"
oc get crd virtualmachines.kubevirt.io
```

```text
registry.redhat.io/openshift-mcp/openshift-mcp-server-rhel9@sha256:a551fd58f7b2a7505a76ba2109ae5a8f031606605490c9c68d60f91f502f6fe5
NAME                          CREATED AT
virtualmachines.kubevirt.io   2026-11-11T17:42:29Z
```

Look at the output: the image comes from `registry.redhat.io/openshift-mcp/openshift-mcp-server-rhel9`, pinned by digest, and the `virtualmachines.kubevirt.io` definition exists. <!-- ev: image-from-catalog -->

## Step 2: Create the namespace and the read-only identity

Apply a namespace `mcp-demo`, a service account `mcp-viewer`, and two cluster role bindings: `view`, and `cluster-monitoring-view`. The second role lets the identity read metrics, which the `netedge_query_prometheus` tool needs.

```sh
oc apply -f 01-identity.yaml
```

```text
namespace/mcp-demo created
serviceaccount/mcp-viewer created
clusterrolebinding.rbac.authorization.k8s.io/mcp-viewer-view created
clusterrolebinding.rbac.authorization.k8s.io/mcp-viewer-monitoring created
```

Ask the cluster what the identity may do. The first two commands test reads, the last two test a secret and a change.

```sh
SA=system:serviceaccount:mcp-demo:mcp-viewer
oc auth can-i list pods --all-namespaces --as=$SA
oc auth can-i get virtualmachines.kubevirt.io -n mcp-demo --as=$SA
oc auth can-i get secrets -n mcp-demo --as=$SA
oc auth can-i delete virtualmachines.kubevirt.io -n mcp-demo --as=$SA
```

```text
yes
yes
no
no
```

Look at the four answers: `yes`, `yes`, `no`, `no`. The `view` role grants `get`, `list` and `watch` on pods and KubeVirt resources and grants nothing on secrets. <!-- ev: view-role-rules -->

## Step 3: Deploy the server with write tools off

Apply the server's settings, then the service account, service and deployment for the server. Then expose it with a route. The service carries an annotation that makes the cluster issue a serving certificate for it. The route re-encrypts traffic and trusts the cluster's service CA.

```sh
oc apply -f 02-config.yaml
envsubst < 03-server.yaml | oc apply -f -
oc rollout status deployment/openshift-mcp-server -n mcp-demo --timeout=180s
oc get configmap openshift-service-ca.crt -n mcp-demo -o jsonpath='{.data.service-ca\.crt}' > "$MCP_WORK/service-ca.crt"
oc create route reencrypt openshift-mcp-server -n mcp-demo --service=openshift-mcp-server --port=https --dest-ca-cert="$MCP_WORK/service-ca.crt" --insecure-policy=Redirect
export MCP_URL="https://$(oc get route openshift-mcp-server -n mcp-demo -o jsonpath='{.spec.host}')/mcp"
echo "$MCP_URL"
```

```text
configmap/openshift-mcp-server-config created
serviceaccount/openshift-mcp-server created
service/openshift-mcp-server created
deployment.apps/openshift-mcp-server created
Waiting for deployment "openshift-mcp-server" rollout to finish: 0 of 1 updated replicas are available...
deployment "openshift-mcp-server" successfully rolled out
route.route.openshift.io/openshift-mcp-server created
https://openshift-mcp-server-mcp-demo.apps.sno-v5.ibmcloud.private/mcp
```

Look at the rollout line and the URL: the deployment reports `successfully rolled out` and the URL ends in `/mcp`. A reencrypt route needs a destination CA certificate so that the router trusts the service's certificate. <!-- ev: reencrypt-dest-ca -->

The settings in `02-config.yaml` set the limits you test in the next steps:

| Setting | Effect |
|---------|--------|
| `read_only = true` | The server offers only tools marked read-only. |
| `toolsets = ["core", "config", "kubevirt", "netedge"]` | Only these toolsets load. `core` and `config` are the defaults; `kubevirt` and `netedge` are off by default. |
| `require_oauth = true` and `skip_jwt_verification = true` | A request without a bearer token is refused. The server does not validate the token; the cluster does. |
| `cluster_auth_mode = "passthrough"` | Each call reaches the Kubernetes API with the caller's token. |
| `denied_resources` | Secrets and all `rbac.authorization.k8s.io/v1` kinds are refused, even if the caller's token could read them. |

<!-- ev: read-only-meaning -->
<!-- ev: toolsets-defaults -->
<!-- ev: passthrough-meaning -->
<!-- ev: denied-resources-meaning -->

## Step 4: Mint a token and check the server without an AI client

Save the cluster's ingress CA so your workstation trusts the route, and mint a token for `mcp-viewer` that lasts two hours. The token goes into a file in `$MCP_WORK` and into one environment variable. Neither command prints it. When the token expires, run the last three commands again.

```sh
oc get configmap default-ingress-cert -n openshift-config-managed -o jsonpath='{.data.ca-bundle\.crt}' > "$MCP_WORK/ingress-ca.crt"
oc create token mcp-viewer -n mcp-demo --duration=2h > "$MCP_WORK/token"
chmod 600 "$MCP_WORK/token"
export MCP_TOKEN=$(cat "$MCP_WORK/token")
```

`mcp-call.py` sends MCP requests to the server over HTTPS with the CA you saved. First send a request with no token, then list the tools with the token.

```sh
python3 mcp-call.py list --no-token
python3 mcp-call.py list
```

```text
HTTP 401 Unauthorized
events_list                      readOnly=True destructive=False
get_coredns_config               readOnly=True destructive=False
get_router_config                readOnly=True destructive=False
get_router_info                  readOnly=True destructive=False
get_router_sessions              readOnly=True destructive=False
get_service_endpoints            readOnly=True destructive=False
inspect_route                    readOnly=True destructive=False
namespaces_list                  readOnly=True destructive=False
netedge_query_prometheus         readOnly=True destructive=False
nodes_log                        readOnly=True destructive=False
nodes_stats_summary              readOnly=True destructive=False
nodes_top                        readOnly=True destructive=False
pods_get                         readOnly=True destructive=False
pods_list                        readOnly=True destructive=False
pods_list_in_namespace           readOnly=True destructive=False
pods_log                         readOnly=True destructive=False
pods_top                         readOnly=True destructive=False
probe_dns_local                  readOnly=True destructive=False
probe_http                       readOnly=True destructive=False
projects_list                    readOnly=True destructive=False
resources_get                    readOnly=True destructive=False
resources_list                   readOnly=True destructive=False
vm_guest_info                    readOnly=True destructive=False
vm_troubleshoot                  readOnly=True destructive=False
24 tools
```

Look at the first output: the server refuses the request with no token. Look at the second: the list holds tools from `core`, `config`, `kubevirt` and `netedge`, and every line shows `readOnly=True`. Tools that create, change or delete resources, such as `vm_create`, `vm_lifecycle`, `pods_delete` and `resources_delete`, are absent. In read-only mode a tool that is not offered cannot be called. <!-- ev: tools-list-readonly -->

## Step 5: Create a virtual machine to inspect

Create a small Fedora VM in `mcp-demo` from the cluster's `fedora` data source.

```sh
oc apply -f 04-vm.yaml
oc wait --for=condition=Ready vm/mcp-demo-vm -n mcp-demo --timeout=600s
oc get vmi -n mcp-demo
```

```text
virtualmachine.kubevirt.io/mcp-demo-vm created
virtualmachine.kubevirt.io/mcp-demo-vm condition met
NAME          AGE   PHASE     IP           NODENAME                               READY
mcp-demo-vm   86s   Running   10.128.1.1   sno-v5-host1.sno-v5.ibmcloud.private   True
```

Look at the `PHASE` column: the VM instance is `Running`. <!-- ev: vm-running -->

## Step 6: Connect Claude Code

`05-client-mcp.json` defines one server named `openshift`. It reads the URL and the token from environment variables, so the file holds no secret.

```json
{
  "mcpServers": {
    "openshift": {
      "type": "http",
      "url": "${MCP_URL}",
      "headers": {
        "Authorization": "Bearer ${MCP_TOKEN}"
      }
    }
  }
}
```

Claude Code expands `${VAR}` in the `url` and `headers` values of an MCP configuration. <!-- ev: cc-env-expansion -->

Start Claude Code in a subshell with these options:

- `--mcp-config` and `--strict-mcp-config` load only this file, so nothing is added to your Claude Code settings.
- `NODE_EXTRA_CA_CERTS` makes Claude Code trust the cluster's ingress CA. <!-- ev: cc-ca -->
- `unset KUBECONFIG` and `--disallowedTools Bash` keep the administrator login out of reach: Claude Code has no shell tool, so its only route to the cluster is the MCP server.

```sh
(unset KUBECONFIG; NODE_EXTRA_CA_CERTS="$MCP_WORK/ingress-ca.crt" claude --strict-mcp-config --mcp-config 05-client-mcp.json --disallowedTools Bash)
```

In the Claude Code session, run `/mcp`.

```text
MCP servers: [{'name': 'openshift', 'status': 'connected'}]
MCP tools offered: 24
MCP prompts: cluster-health-check, hco-status, vm-troubleshoot, windows-golden-image
```

Look at the panel: the server `openshift` shows as connected. Claude Code asks you to approve each MCP tool call the first time it runs. Read the call before you approve it. Red Hat's [AI safety guidance for this server](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/ai-app-mcp-server-ai-safety.adoc) recommends a human approval step in the client for write actions. <!-- ev: hitl -->

Other clients take the same three values: the URL in `$MCP_URL`, the header `Authorization: Bearer <token>`, and trust for the CA in `$MCP_WORK/ingress-ca.crt`. A client that does not expand environment variables takes the token as a literal value. Read it from `$MCP_WORK/token` and keep the client's file out of version control.

## Step 7: Inspect workloads, a VM and ingress

Ask these three questions in the Claude Code session. Each one uses a different toolset.

1. **Workloads (`core`):** `List the pods in the namespace mcp-demo and say which are ready.`
2. **A VM (`kubevirt`):** `Describe the virtual machine mcp-demo-vm in mcp-demo: its run strategy, its disk, and its state.` Then run the server's troubleshooting prompt: `/mcp__openshift__vm-troubleshoot` with the namespace `mcp-demo` and the name `mcp-demo-vm`. Claude Code runs an MCP prompt when you type `/mcp__` followed by the server name, two underscores and the prompt name. <!-- ev: cc-prompt-name -->
3. **Ingress (`netedge`):** `Inspect the route openshift-mcp-server in mcp-demo, check that its service has ready endpoints, and show the cluster's CoreDNS configuration.` Then: `Use netedge_query_prometheus with the diagnostic target ingress and summarise the result.`

```text
Question 1 tool calls: pods_list_in_namespace {"namespace": "mcp-demo"}
Both pods in mcp-demo are ready:
- openshift-mcp-server-6f6b7894c8-tr4kd: 1/1, Running, 0 restarts
- virt-launcher-mcp-demo-vm-tplzm: 2/2, Running, 0 restarts (the pod for the VM)

Question 2 tool calls: resources_get {"apiVersion":"kubevirt.io/v1","kind":"VirtualMachine","name":"mcp-demo-vm","namespace":"mcp-demo"}
Run strategy Always. One virtio root disk, rootdisk, backed by DataVolume mcp-demo-vm-root (30Gi,
cloned from the fedora DataSource). State Running, Ready=True, guest agent connected.
Prompt /mcp__openshift__vm-troubleshoot mcp-demo mcp-demo-vm: Status Running, root cause none found.

Question 3 tool calls: inspect_route, get_coredns_config, get_service_endpoints
Route admitted, re-encrypt, one ready endpoint 10.128.0.254:8443, CoreDNS Corefile on port 5353.
Then netedge_query_prometheus {"diagnostic_target":"ingress"}: ingress healthy; only the console
route shows non-2xx responses, about 0.026 per second.
```


Look at the tool calls Claude Code lists for each question: pods use `pods_list_in_namespace`, the VM uses `resources_get` and the prompt `vm-troubleshoot`, and ingress uses `inspect_route`, `get_service_endpoints`, `get_coredns_config` and `netedge_query_prometheus`. Compare the answers with `oc get pods -n mcp-demo`, `oc get vm mcp-demo-vm -n mcp-demo -o yaml` and `oc get route openshift-mcp-server -n mcp-demo`. <!-- ev: use-core --> <!-- ev: use-kubevirt --> <!-- ev: use-netedge -->

`inspect_route` redacts private keys and certificates in the route. <!-- ev: netedge-redaction -->

## Step 8: See what the server refuses

The server refuses in three ways, and each has a different cause. Exit Claude Code with `/exit` and run these checks in the terminal from step 1.

**A denied kind.** Ask for the secrets in `mcp-demo`. Secrets are on the server's deny list, and the identity has no right to read them either.

```sh
python3 mcp-call.py call resources_list '{"apiVersion":"v1","kind":"Secret","namespace":"mcp-demo"}'
```

```text
isError=True
failed to list resources: Get "https://kubernetes.default.svc/api/v1/namespaces/mcp-demo/secrets": resource not allowed: /v1, Kind=Secret
```

Look at the output: the call fails, and the server's deny list names the kind. <!-- ev: refuse-secret -->

**A tool the identity may not run.** The `netedge` router tools run commands in the router pods, which needs the `pods/exec` right in `openshift-ingress`. The `view` role does not grant it, so the tools are offered but the cluster refuses the call.

```sh
python3 mcp-call.py call get_router_info '{}'
oc auth can-i create pods/exec -n openshift-ingress --as=system:serviceaccount:mcp-demo:mcp-viewer
```

```text
isError=True
unable to upgrade connection: pods "router-default-66894fc557-9s4tt" is forbidden: User "system:serviceaccount:mcp-demo:mcp-viewer" cannot create resource "pods/exec" in API group "" in the namespace "openshift-ingress"
no
```

Look at the output: the call fails with a `forbidden` message from the cluster, and `oc auth can-i` answers `no`. Read-only mode does not hide these tools, because they are marked read-only; cluster RBAC is what stops them. <!-- ev: refuse-router-exec -->

**A write tool, enabled.** Apply the same settings with `read_only = false` and `disable_destructive = false`, restart the server, and list the tools again. The image's built-in defaults turn both on, so both must be set to `false` to get write tools. <!-- ev: image-defaults -->

```sh
oc apply -f 06-config-writes-on.yaml
oc rollout restart deployment/openshift-mcp-server -n mcp-demo
oc rollout status deployment/openshift-mcp-server -n mcp-demo --timeout=180s
python3 mcp-call.py list | grep -E "vm_lifecycle|pods_delete|resources_delete|tools$"
python3 mcp-call.py call vm_lifecycle '{"namespace":"mcp-demo","name":"mcp-demo-vm","action":"stop"}'
oc get vm mcp-demo-vm -n mcp-demo -o jsonpath='{.spec.runStrategy}{"\n"}'
```

```text
configmap/openshift-mcp-server-config configured
deployment.apps/openshift-mcp-server restarted
deployment "openshift-mcp-server" successfully rolled out
pods_delete                      readOnly=False destructive=True
resources_delete                 readOnly=False destructive=True
vm_lifecycle                     readOnly=False destructive=True
35 tools
isError=True
failed to stop VirtualMachine: virtualmachines.kubevirt.io "mcp-demo-vm" is forbidden: User "system:serviceaccount:mcp-demo:mcp-viewer" cannot update resource "virtualmachines" in API group "kubevirt.io" in the namespace "mcp-demo"
Always
```

Look at the output: the write tools are in the list, `vm_lifecycle` fails with a `forbidden` message, and the VM's run strategy is still `Always`. The server's settings decide which tools exist; the token's role decides what a tool may do. Turn write tools off again:

```sh
oc apply -f 02-config.yaml
oc rollout restart deployment/openshift-mcp-server -n mcp-demo
oc rollout status deployment/openshift-mcp-server -n mcp-demo --timeout=180s
python3 mcp-call.py list | grep -E "vm_lifecycle|pods_delete|tools$"
```

```text
configmap/openshift-mcp-server-config configured
deployment.apps/openshift-mcp-server restarted
deployment "openshift-mcp-server" successfully rolled out
24 tools
```

Look at the last output: `vm_lifecycle` and `pods_delete` are gone from the list, and the count is back to 24. Right after a restart the route can take a few seconds to send traffic to the new pod, so if the last command prints nothing, run it again. <!-- ev: writes-on-rbac -->

## Clean-up

Exit Claude Code if it is still running, then remove the demo, the server, the identity and the local files.

```sh
oc delete -f 04-vm.yaml
oc delete route openshift-mcp-server -n mcp-demo
envsubst < 03-server.yaml | oc delete -f -
oc delete -f 02-config.yaml
oc delete -f 01-identity.yaml
rm -rf "$MCP_WORK"
unset MCP_WORK MCP_IMAGE MCP_URL MCP_TOKEN SA
oc get ns mcp-demo; oc get clusterrolebinding mcp-viewer-view mcp-viewer-monitoring
```

```text
virtualmachine.kubevirt.io "mcp-demo-vm" deleted from mcp-demo namespace
route.route.openshift.io "openshift-mcp-server" deleted from mcp-demo namespace
namespace "mcp-demo" deleted
clusterrolebinding.rbac.authorization.k8s.io "mcp-viewer-view" deleted
clusterrolebinding.rbac.authorization.k8s.io "mcp-viewer-monitoring" deleted
Error from server (NotFound): namespaces "mcp-demo" not found
Error from server (NotFound): clusterrolebindings.rbac.authorization.k8s.io "mcp-viewer-view" not found
Error from server (NotFound): clusterrolebindings.rbac.authorization.k8s.io "mcp-viewer-monitoring" not found
```

Look at the last two commands: they report that the namespace and both cluster role bindings are gone. Deleting the namespace removes the VM's disk, the service account and the serving certificate secret. Issued tokens stop working when the service account is deleted. The token file was in `$MCP_WORK`, which the `rm` command removes. <!-- ev: cleanup -->

## Next steps

- Read what each toolset offers: the [OpenShift MCP server configuration reference](https://github.com/openshift/openshift-mcp-server/blob/main/docs/configuration.md) and the [netedge toolset guide](https://github.com/openshift/openshift-mcp-server/blob/main/docs/openshift/NETEDGE.md).
- Add the OVN-Kubernetes diagnostics: the [OVN-Kubernetes toolset guide](https://github.com/openshift/openshift-mcp-server/blob/main/docs/openshift/ovn-kubernetes.md).
- Replace the shared bearer token with one identity per person: the [OAuth and authorization settings](https://github.com/openshift/openshift-mcp-server/blob/main/docs/configuration.md#oauth-and-authorization) cover Keycloak and Microsoft Entra ID token exchange.
- See how OpenShift Lightspeed uses the same server: [Connect OpenShift Lightspeed to IBM watsonx.ai](../lightspeed/README.md).

## Where these come from

- OpenShift MCP server configuration reference: [https://github.com/openshift/openshift-mcp-server/blob/main/docs/configuration.md](https://github.com/openshift/openshift-mcp-server/blob/main/docs/configuration.md)
- OpenShift MCP server: OAuth and authorization settings: [https://github.com/openshift/openshift-mcp-server/blob/main/docs/configuration.md#oauth-and-authorization](https://github.com/openshift/openshift-mcp-server/blob/main/docs/configuration.md#oauth-and-authorization)
- OpenShift MCP server: netedge toolset guide: [https://github.com/openshift/openshift-mcp-server/blob/main/docs/openshift/NETEDGE.md](https://github.com/openshift/openshift-mcp-server/blob/main/docs/openshift/NETEDGE.md)
- OpenShift MCP server: OVN-Kubernetes toolset guide: [https://github.com/openshift/openshift-mcp-server/blob/main/docs/openshift/ovn-kubernetes.md](https://github.com/openshift/openshift-mcp-server/blob/main/docs/openshift/ovn-kubernetes.md)
- Red Hat: AI safety guidance for the MCP server: [https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/ai-app-mcp-server-ai-safety.adoc](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/ai-app-mcp-server-ai-safety.adoc)
