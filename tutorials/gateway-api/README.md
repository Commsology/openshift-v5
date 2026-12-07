# Route traffic with Gateway API 1.5.1 on OpenShift 5.0

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Enable the built-in Gateway API in OpenShift 5.0, then route web traffic to two apps and a VM by header, path and weight, with the new CORS filter.

Time: 45 minutes

By the end of this tutorial you will have:

- a `GatewayClass` that enables Gateway API and installs its control plane with no operator subscription;
- a `Gateway` that works on a cluster with no cloud load balancer;
- an `HTTPRoute` that sends requests to two pods and a VM by header, path and traffic weight;
- a route that answers a CORS preflight request for one origin;
- a clean-up that removes the routes, the Gateway, the `GatewayClass` and the control plane it installed.

![A workstation reaches the Gateway demo-gateway in the openshift-ingress namespace through oc port-forward. The GatewayClass openshift-default sits above it in the cluster. The Gateway passes requests to the HTTPRoute demo-route in the gateway-demo namespace, which sends them to the pods app-v1 and app-v2 and the VM web-vm.](images/gateway-api.drawio.svg)

[Download the diagram](images/gateway-api.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels are already there.

1. The `GatewayClass` `openshift-default` enables Gateway API and installs the Istio control plane.
2. The `Gateway` `demo-gateway` has one HTTP listener and a `ClusterIP` Service.
3. The `HTTPRoute` `demo-route` matches a header, a path and a traffic weight.
4. The backends are the pods `app-v1` and `app-v2` and the VM `web-vm`.

## Terms used in this page

- **Gateway API**: the Kubernetes API for routing traffic into a cluster. It replaces the older Ingress API and has separate resources for the platform, the cluster administrator and the application owner.
- **GatewayClass**: the resource that names the controller. On OpenShift 5.0 the one controller name allowed is `openshift.io/gateway-controller/v1`.
- **Gateway**: a listener, with a port and a host name, backed by a proxy that OpenShift starts for it.
- **HTTPRoute**: the rules that attach to a Gateway and send matching requests to Services.
- **CORS**: Cross-Origin Resource Sharing, the response headers that tell a browser which other web sites may call this one. Gateway API 1.5 adds a CORS filter to `HTTPRoute`.
- **Ingress Operator**: the OpenShift operator that installs and manages the Gateway API controller. It runs a lightweight Istio control plane for it.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator.
- `curl` on your workstation.
- A default storage class that supports VM disk cloning. The VM disk is 30 GiB, thin provisioned.
- OpenShift Virtualization installed, with the `centos-stream9` boot source in `openshift-virtualization-os-images`.

A bare metal cluster with platform `None` has no cloud load balancer. This tutorial uses one. OpenShift documents MetalLB as the tested way to give a Gateway an address on this kind of cluster, and does not support a `NodePort` instead. This page changes nothing outside the Gateway's own objects: it asks for a `ClusterIP` Service and reaches it from your workstation with `oc port-forward`, which goes through the API server. This is a shortcut for trying the feature and is not a supported production setup.

<!-- ev: no-load-balancer -->

Run the commands from `tutorials/gateway-api`. Download the files for this tutorial from this page: [openshift-v5-gateway-api.tar.gz](../../openshift-v5-gateway-api.tar.gz). Unpack it and run the commands from the folder it makes.

Four manifests name a host in the domain `gwapi.apps.<APPS_DOMAIN>`. `<APPS_DOMAIN>` is the cluster's apps domain, the part of the console address after `console-openshift-console.apps.`. Before step 3, replace the apps domain in `02-gateway.yaml`, `05-httproute.yaml`, `06-httproute-split.yaml` and `07-httproute-cors.yaml`, and use the same domain in the `HOST` line of step 6.

## Step 1: Check the Gateway API resources

Check that the cluster already has the 1.5.1 Gateway API definitions, and that no `GatewayClass` exists yet.

```sh
oc get crd gateways.gateway.networking.k8s.io -o jsonpath='{.metadata.annotations.gateway\.networking\.k8s\.io/bundle-version}{" "}{.metadata.annotations.gateway\.networking\.k8s\.io/channel}{"\n"}'
oc get crd | grep -c istio
oc get gatewayclass
oc get pods -n openshift-ingress
```

```text
v1.5.1 standard
0
No resources found
NAME                              READY   STATUS    RESTARTS       AGE
router-default-66894fc557-9s4tt   2/2     Running   11 (20h ago)   21h
```

Look at the first line. The bundle version is `v1.5.1` and the channel is `standard`. The `istio` count is `0`, and `oc get gatewayclass` finds none. Only the router pod runs in `openshift-ingress`.

<!-- ev: crds-1-5-1 -->

## Step 2: Enable Gateway API

Create the `GatewayClass`. Creating it makes the Ingress Operator install a lightweight Istio control plane in `openshift-ingress`. No Subscription and no Service Mesh operator is involved.

<!-- ev: gatewayclass-installs-istio -->

```sh
oc apply -f 01-gatewayclass.yaml
oc wait gatewayclass/openshift-default --for=condition=ControllerInstalled --timeout=5m
oc get gatewayclass openshift-default -o jsonpath='{range .status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
oc get pods -n openshift-ingress
```

```text
gatewayclass.gateway.networking.k8s.io/openshift-default created
gatewayclass.gateway.networking.k8s.io/openshift-default condition met
Accepted=Unknown Waiting for controller
ControllerInstalled=True istiod v1.30-latest installed
CRDsReady=True CRDs installed by cluster-ingress-operator
NAME                                       READY   STATUS              RESTARTS       AGE
istiod-openshift-gateway-f4b67c58f-wp4qk   0/1     ContainerCreating   0              2s
router-default-66894fc557-9s4tt            2/2     Running             11 (20h ago)   21h
```

Look at the conditions. `ControllerInstalled` and `CRDsReady` are `True`. When the wait returns, `Accepted` can still read `Unknown` with `Waiting for controller`, and the new `istiod` pod can still be starting; both were ready a few seconds later. The class installed one pod, `istiod-openshift-gateway`, next to the router, and 15 Istio custom resource definitions. No operator subscription was involved.

## Step 3: Create the Gateway

Create a Gateway in `openshift-ingress`, with one HTTP listener for `*.gwapi.apps.<APPS_DOMAIN>`. The listener accepts routes only from namespaces labelled `gateway-access: "true"`. The annotation `networking.istio.io/service-type: ClusterIP` makes the Gateway's Service a `ClusterIP`, so it gets an address with no load balancer.

```sh
oc apply -f 02-gateway.yaml
oc wait gateway/demo-gateway -n openshift-ingress --for=condition=Programmed --timeout=5m
oc get gateway demo-gateway -n openshift-ingress
oc get svc,pods -n openshift-ingress -l gateway.networking.k8s.io/gateway-name=demo-gateway
```

```text
gateway.gateway.networking.k8s.io/demo-gateway created
gateway.gateway.networking.k8s.io/demo-gateway condition met
NAME           CLASS               ADDRESS                                                              PROGRAMMED   AGE
demo-gateway   openshift-default   demo-gateway-openshift-default.openshift-ingress.svc.cluster.local   True         10s
NAME                                     TYPE        CLUSTER-IP       EXTERNAL-IP   PORT(S)            AGE
service/demo-gateway-openshift-default   ClusterIP   172.30.126.230   <none>        15021/TCP,80/TCP   8s

NAME                                                  READY   STATUS    RESTARTS   AGE
pod/demo-gateway-openshift-default-5dfd7fd586-m6vf4   0/1     Running   0          8s
```

Look at the `ADDRESS` and `PROGRAMMED` columns. The address is the Service's cluster-internal DNS name, and `PROGRAMMED` is `True`; the Gateway was programmed 10 seconds after the apply. The Service type is `ClusterIP`. The gateway pod can still be starting when the wait returns.

## Step 4: Deploy the backends

Create the namespace `gateway-demo`, labelled so the listener accepts its routes. It holds two small web apps, `app-v1` and `app-v2`, and a CentOS Stream 9 VM, `web-vm`. Each answers every request with its own name. The VM's cloud-init starts a web server on port 8080, so the VM needs no login. Each backend has a Service.

```sh
oc apply -f 03-apps.yaml
oc apply -f 04-vm.yaml
oc rollout status deployment/app-v1 deployment/app-v2 -n gateway-demo --timeout=5m
oc wait vm/web-vm -n gateway-demo --for=condition=Ready --timeout=15m
oc get endpoints -n gateway-demo
```

```text
namespace/gateway-demo created
deployment.apps/app-v1 created
service/app-v1 created
deployment.apps/app-v2 created
service/app-v2 created
virtualmachine.kubevirt.io/web-vm created
service/web-vm created
deployment "app-v1" successfully rolled out
deployment "app-v2" successfully rolled out
virtualmachine.kubevirt.io/web-vm condition met
NAME     ENDPOINTS          AGE
app-v1   10.128.1.28:8080   102s
app-v2   10.128.1.29:8080   101s
web-vm   10.128.1.32:8080   101s
```

Look at the `ENDPOINTS` column. Each of the three Services lists one address ending in `:8080`. The VM's address is its address on the pod network.

## Step 5: Create the HTTPRoute

Create a route with three rules, checked in this order: a request with the header `x-version: v2` goes to `app-v2`; a request whose path starts with `/vm` goes to the VM, with `/vm` rewritten to `/`; every other request goes to `app-v1`.

```sh
oc apply -f 05-httproute.yaml
oc wait httproute/demo-route -n gateway-demo --for=jsonpath='{.status.parents[0].conditions[?(@.type=="Accepted")].status}'=True --timeout=2m
oc get gateway demo-gateway -n openshift-ingress -o jsonpath='{.status.listeners[0].attachedRoutes}{"\n"}'
```

```text
httproute.gateway.networking.k8s.io/demo-route created
httproute.gateway.networking.k8s.io/demo-route condition met
1
```

Look at the last line. One route is attached to the listener.

## Step 6: Reach the Gateway from your workstation

Forward a local port to the Gateway's Service in the background. Then send requests with the route's host name in the `Host` header. No DNS record is needed. Run steps 6 to 8 and the clean-up in the same terminal: they use the variables this step sets.

```sh
GW_SVC=$(oc get svc -n openshift-ingress -l gateway.networking.k8s.io/gateway-name=demo-gateway -o jsonpath='{.items[0].metadata.name}')
oc port-forward -n openshift-ingress svc/$GW_SVC 8080:80 >/dev/null 2>&1 &
PF_PID=$!
sleep 3
HOST=demo.gwapi.apps.<APPS_DOMAIN>
curl -s -H "Host: $HOST" http://localhost:8080/
curl -s -H "Host: $HOST" -H "x-version: v2" http://localhost:8080/
curl -s -H "Host: $HOST" http://localhost:8080/vm
```

```text
app-v1
app-v2
web-vm
```

Look at the three lines. The first request returns `app-v1`, the second returns `app-v2` and the third returns `web-vm`: the Gateway sent it to the VM.

<!-- ev: reach-over-port-forward -->

## Step 7: Split traffic between two apps

Change the last rule to send 80 percent of requests to `app-v1` and 20 percent to `app-v2`. Then send 50 requests and count the answers.

```sh
oc apply -f 06-httproute-split.yaml
sleep 5
for i in $(seq 1 50); do curl -s -H "Host: $HOST" http://localhost:8080/; done | sort | uniq -c
```

```text
httproute.gateway.networking.k8s.io/demo-route configured
  39 app-v1
  11 app-v2
```

Look at the counts. Both names appear, and `app-v1` has about four times as many as `app-v2`. The split is random, so the counts vary from run to run.

## Step 8: Add the CORS filter

Gateway API 1.5 adds a `CORS` filter to `HTTPRoute`. Add it to the last rule so that `https://example.com` may call the route with `GET`, and then send the preflight request a browser sends.

<!-- ev: cors-filter -->

```sh
oc apply -f 07-httproute-cors.yaml
sleep 5
curl -s -i -X OPTIONS -H "Host: $HOST" -H "Origin: https://example.com" -H "Access-Control-Request-Method: GET" http://localhost:8080/ | grep -i '^access-control\|^HTTP'
curl -s -i -X OPTIONS -H "Host: $HOST" -H "Origin: https://other.example" -H "Access-Control-Request-Method: GET" http://localhost:8080/ | grep -i '^access-control\|^HTTP'
```

```text
httproute.gateway.networking.k8s.io/demo-route configured
HTTP/1.1 200 OK
access-control-allow-origin: https://example.com
access-control-allow-methods: GET,OPTIONS
access-control-allow-headers: x-version
access-control-max-age: 600
HTTP/1.1 200 OK
access-control-allow-methods: GET,OPTIONS
access-control-allow-headers: x-version
access-control-max-age: 600
```

Look at the two outputs. The first has an `access-control-allow-origin` header with `https://example.com`, and `access-control-max-age` is `600`. The second has no `access-control-allow-origin` header, so a browser blocks the request. Both preflights return HTTP 200 with the same allowed methods, headers and maximum age.

## Clean-up

Stop the port-forward, then delete the route, the Gateway, the namespace and the `GatewayClass`. Deleting the last `GatewayClass` makes the Ingress Operator uninstall the Istio control plane. The Gateway API definitions stay, because the platform owns them.

```sh
kill $PF_PID
unset GW_SVC PF_PID HOST
oc delete namespace gateway-demo --wait=true
oc delete gateway demo-gateway -n openshift-ingress --wait=true
oc delete gatewayclass openshift-default --wait=true
oc get pods,svc -n openshift-ingress
oc get gatewayclass,gateway -A
oc get pv | grep gateway-demo
oc get dnsrecords -n openshift-ingress-operator
```

```text
namespace "gateway-demo" deleted
gateway.gateway.networking.k8s.io "demo-gateway" deleted from openshift-ingress namespace
gatewayclass.gateway.networking.k8s.io "openshift-default" deleted
NAME                              READY   STATUS    RESTARTS       AGE
pod/router-default-66894fc557-9s4tt   2/2     Running   11 (20h ago)   21h

NAME                              TYPE        CLUSTER-IP     EXTERNAL-IP   PORT(S)                   AGE
service/router-internal-default   ClusterIP   172.30.48.56   <none>        80/TCP,443/TCP,1936/TCP   21h
No resources found
No resources found in openshift-ingress-operator namespace.
```

Look at the output. Only the router pod and its Service remain in `openshift-ingress`. There is no `GatewayClass`, no Gateway and no volume from the VM. The list of DNS records shows whether the Gateway's record was removed.

<!-- ev: cleanup-uninstalls-istio -->

## Next steps

- Read [Gateway API with the Ingress Operator](https://github.com/openshift/openshift-docs/tree/enterprise-5.0/networking/ingress_load_balancing/configuring_gateway_api) for HTTPS listeners, gRPC routes and DNS.
- Read the [Gateway API CORS guide](https://gateway-api.sigs.k8s.io/guides/user-guides/http-cors/) for the filter's fields.
- To give a Gateway a real address on a bare metal cluster, install MetalLB, the load balancer controller OpenShift documents for this case.

## Where these come from

- [Gateway API with the Ingress Operator (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/tree/enterprise-5.0/networking/ingress_load_balancing/configuring_gateway_api)
- [On-premise Gateway API routing requirements (Red Hat OpenShift 5.0 docs)](https://github.com/openshift/openshift-docs/blob/enterprise-5.0/modules/on-premise-gateway-routing-requirements.adoc)
- [Gateway API CORS guide (Kubernetes Gateway API project)](https://gateway-api.sigs.k8s.io/guides/user-guides/http-cors/)
