# Pin an HAProxy version on an OpenShift 5.0 router

<!-- evidence: executed where=sno-v5 date=2026-11-13 -->

Run a second OpenShift 5.0 Ingress Controller on HAProxy 2.8 next to the default one on 3.2, compare their replies to the same route, then switch versions.

Time: 40 minutes

By the end of this tutorial you will have:

- the `haproxyVersion` field and `effectiveHAProxyVersion` status of the default Ingress Controller, read without changing it;
- a second Ingress Controller that serves only labelled routes on a bare metal cluster with no cloud load balancer;
- the replies of HAProxy 2.8 and 3.2 to the same route, side by side;
- a second Ingress Controller switched between 2.8 and 3.2 and returned to the release default;
- a clean-up that removes the second Ingress Controller and the demo app.

![A workstation sends requests with oc port-forward to two routers in the openshift-ingress namespace: router-default on HAProxy 3.2 and router-haproxy-demo on HAProxy 2.8. Both routers send the route web to the Service web in the haproxy-demo namespace.](images/ingress-haproxy-version.drawio.svg)

[Download the diagram](images/ingress-haproxy-version.drawio.svg) to open and edit it in draw.io.

Bold labels are created on this page; grey labels are already there.

1. The second Ingress Controller `haproxy-demo` runs `router-haproxy-demo` on node ports 8080, 8443 and 1937.
2. The route `web` carries the label `ingress-shard: haproxy-demo`, so both routers admit it.
3. The `web` deployment and its Service are the backend.

## Terms used in this page

- **Ingress Controller**: the OpenShift component that runs HAProxy routers and admits routes. The `IngressController` resource in `openshift-ingress-operator` configures one.
- **HAProxy**: the open source proxy inside each router pod. OpenShift 5.0 ships versions 3.2.22 and 2.8.27.
- **Route**: the OpenShift resource that maps a host name to a Service.
- **Shard**: a subset of routes that one Ingress Controller serves, chosen by a label selector. Red Hat calls this Ingress sharding.
- **HostNetwork**: an endpoint publishing type. The router pod listens on ports of the node itself, so no load balancer is needed.
- **Pin**: set `spec.haproxyVersion` to a value, so a later cluster update does not change the version.

## Before you begin

You need:

- `oc` logged in to your cluster as a cluster administrator. Set `KUBECONFIG` to the path of your kubeconfig file.
- `curl`, `nc` and a POSIX shell on your workstation.
- Free ports 8080, 8443 and 1937 on the node, and free local port 18080 on your workstation.

The tutorial runs on a bare metal cluster with platform `None`, which has no cloud load balancer. The default Ingress Controller uses the `HostNetwork` publishing type on ports 80, 443 and 1936. The second Ingress Controller uses `HostNetwork` on ports 8080, 8443 and 1937, because the first holds the standard ports. The documentation for the field says these ports must not coincide with the cluster's NodePort range.

<!-- ev: default-untouched -->
The default Ingress Controller has no route selector, so it also admits routes that carry the shard label. The demo route is therefore served by both Ingress Controllers, one on HAProxy 3.2 and one on 2.8. That is what lets one request set meet both versions.

Run the commands from `tutorials/ingress-haproxy-version`. Download the files for this tutorial from this page: [openshift-v5-ingress-haproxy-version.tar.gz](../../openshift-v5-ingress-haproxy-version.tar.gz). Unpack it and run the commands from the folder it makes.

`manifests/01-app.yaml`, `manifests/02-ingresscontroller.yaml` and `scripts/probe.sh` use a host name under the domain `shard.<CLUSTER_DOMAIN>`. `<CLUSTER_DOMAIN>` is your cluster's base domain, the part of the API address after `api.`. Replace it in those three files before step 3.

## Step 1: Check the default Ingress Controller

Read the version, the publishing type and the route selector of the default Ingress Controller. The default is not changed in this tutorial.

```sh
oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.spec.haproxyVersion}{"|"}{.status.effectiveHAProxyVersion}{"\n"}'
oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.status.endpointPublishingStrategy}{"\n"}'
oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='{.spec.routeSelector}{"\n"}'
```

```text
|3.2
{"hostNetwork":{"httpPort":80,"httpsPort":443,"protocol":"TCP","statsPort":1936},"type":"HostNetwork"}

```

<!-- ev: haproxy-field-default -->
The first field of the first line is empty and the last line is empty. Both are expected. An empty `spec.haproxyVersion` means the release default, which is HAProxy 3.2 in OpenShift 5.0, and the effective version is `3.2`. An empty `routeSelector` line means the default Ingress Controller admits every route.

<!-- ev: ga-status -->
The `spec.haproxyVersion` field takes the values `2.8` and `3.2`. It is generally available in OpenShift 5.0. [Red Hat: OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-networking_release-notes)

## Step 2: Check that the node ports are free

The second Ingress Controller listens on node ports 8080, 8443 and 1937. List the listening TCP ports on the node and look for those three.

```sh
oc debug node/$(oc get nodes -o jsonpath='{.items[0].metadata.name}') -- chroot /host ss -ltn
```

```text
State  Recv-Q Send-Q Local Address:Port  Peer Address:Port
LISTEN 0      4096         0.0.0.0:80         0.0.0.0:*   
LISTEN 0      4096         0.0.0.0:443        0.0.0.0:*   
LISTEN 0      4096               *:1936             *:*   
LISTEN 0      4096               *:8081             *:*   
```

The output is trimmed to the lines for ports 80, 443, 1936 and 8081. Port 8081 is in use by another process on the node. Ports 8080, 8443 and 1937 do not appear in the `Local Address:Port` column, so they are free.

## Step 3: Deploy the demo app and its route

Create the `haproxy-demo` namespace, a web server, a Service, and a route that carries the label `ingress-shard: haproxy-demo`. The second Ingress Controller selects routes by that label.

```sh
oc apply -f manifests/01-app.yaml
oc rollout status deployment/web -n haproxy-demo
oc get route web -n haproxy-demo -o jsonpath='{range .status.ingress[*]}{.routerName}{" admitted="}{.conditions[0].status}{"\n"}{end}'
```

```text
namespace/haproxy-demo created
deployment.apps/web created
service/web created
route.route.openshift.io/web created
deployment "web" successfully rolled out
default admitted=True
```

Only the `default` router has admitted the route so far.

## Step 4: Create the second Ingress Controller on HAProxy 2.8

Create an Ingress Controller named `haproxy-demo`. Its `haproxyVersion` is `2.8`, its route selector matches the label from step 3, and it publishes on the node ports from step 2.

```sh
oc apply -f manifests/02-ingresscontroller.yaml
oc rollout status deployment/router-haproxy-demo -n openshift-ingress
oc get ingresscontroller haproxy-demo -n openshift-ingress-operator -o jsonpath='{.spec.haproxyVersion}{"|"}{.status.effectiveHAProxyVersion}{"\n"}'
```

```text
ingresscontroller.operator.openshift.io/haproxy-demo created
deployment "router-haproxy-demo" successfully rolled out
2.8|2.8
```

<!-- ev: effective-version -->
The `spec.haproxyVersion` field is `2.8` and the `effectiveHAProxyVersion` status is `2.8`.

<!-- ev: shard-hostnetwork -->
The manifest sets `domain` to `shard.<CLUSTER_DOMAIN>`, which is outside the cluster's apps domain `apps.<CLUSTER_DOMAIN>`. <!-- ev: domain-outside-base -->The Operator accepted it. The router publishes on `HostNetwork` ports 8080, 8443 and 1937.

## Step 5: Confirm the version inside each router pod

Ask the HAProxy binary in each router pod for its version. The Operator status says which version it selected; the binary says which one runs.

Each router pod holds the HAProxy binary of the selected version in its `haproxy` container. That container is an init container, and `oc exec` into it still works. The `router` container reports 3.2.22 in both pods, so use `-c haproxy`.

```sh
oc exec -n openshift-ingress deploy/router-default -c haproxy -- haproxy -v
oc exec -n openshift-ingress deploy/router-haproxy-demo -c haproxy -- haproxy -v
oc get route web -n haproxy-demo -o jsonpath='{range .status.ingress[*]}{.routerName}{" admitted="}{.conditions[0].status}{"\n"}{end}'
```

```text
HAProxy version 3.2.22-1e52168e9 2026/07/29 - https://haproxy.org/
Status: long-term supported branch - will stop receiving fixes around Q2 2030.
HAProxy version 2.8.27-886163499 2026/07/29 - https://haproxy.org/
Status: long-term supported branch - will stop receiving fixes around Q2 2028.
default admitted=True
haproxy-demo admitted=True
```

The output is trimmed to the version and status lines. <!-- ev: binary-versions -->
The default router runs HAProxy 3.2.22 and the `haproxy-demo` router runs 2.8.27. Both routers have admitted the route.

## Step 6: Send the same requests to both versions

The script sends three requests to the demo route: a normal request, a request with a 40,000-character URI, and a request with a 40,000-character header. It starts a new `oc port-forward` to the router pod for each request, waits until the local port answers, sends the request and stops the forward. It prints the HTTP status of each.

```sh
./scripts/probe.sh openshift-ingress router-default 80
./scripts/probe.sh openshift-ingress router-haproxy-demo 8080
```

```text
normal request:    200
oversized URI:     414
oversized header:  431
normal request:    200
oversized URI:     400
oversized header:  400
```

Red Hat's 5.0 release notes say HAProxy 3.2 returns HTTP 414 for a request that exceeds the URI size limit and HTTP 431 for one that exceeds the header size limit, where the earlier behaviour was HTTP 400. [Red Hat: OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-networking_release-notes) <!-- ev: status-codes -->
The default router (3.2) returns 414 and 431. The `haproxy-demo` router (2.8) returns 400 for both. The normal request returns 200 on both.

An application that tests for 400 on oversized requests, or a gateway in front of a VM web service that maps status codes, sees this change when the router moves to 3.2.

## Step 7: Switch the second Ingress Controller to 3.2

Set `haproxyVersion` to `3.2` on the `haproxy-demo` Ingress Controller, wait for the router pod to restart, and send the same requests.

```sh
oc patch ingresscontroller/haproxy-demo -n openshift-ingress-operator --type=merge -p '{"spec":{"haproxyVersion":"3.2"}}'
oc rollout status deployment/router-haproxy-demo -n openshift-ingress
oc get ingresscontroller haproxy-demo -n openshift-ingress-operator -o jsonpath='{.status.effectiveHAProxyVersion}{"\n"}'
./scripts/probe.sh openshift-ingress router-haproxy-demo 8080
```

```text
ingresscontroller.operator.openshift.io/haproxy-demo patched
deployment "router-haproxy-demo" successfully rolled out
3.2
normal request:    200
oversized URI:     414
oversized header:  431
```

The status is `3.2` and the oversized requests now return 414 and 431, the same as the default router.

## Step 8: Switch back to 2.8, then to the release default

Set the version back to `2.8` and send the requests. Then remove the field, so the Ingress Controller follows the release default again. The last `rollout status` can take about 100 seconds after the field is removed.

```sh
oc patch ingresscontroller/haproxy-demo -n openshift-ingress-operator --type=merge -p '{"spec":{"haproxyVersion":"2.8"}}'
oc rollout status deployment/router-haproxy-demo -n openshift-ingress
./scripts/probe.sh openshift-ingress router-haproxy-demo 8080
oc patch ingresscontroller/haproxy-demo -n openshift-ingress-operator --type=json -p '[{"op":"remove","path":"/spec/haproxyVersion"}]'
oc rollout status deployment/router-haproxy-demo -n openshift-ingress
oc get ingresscontroller haproxy-demo -n openshift-ingress-operator -o jsonpath='{.spec.haproxyVersion}{"|"}{.status.effectiveHAProxyVersion}{"\n"}'
```

```text
ingresscontroller.operator.openshift.io/haproxy-demo patched
deployment "router-haproxy-demo" successfully rolled out
normal request:    200
oversized URI:     400
oversized header:  400
ingresscontroller.operator.openshift.io/haproxy-demo patched
deployment "router-haproxy-demo" successfully rolled out
|3.2
```

With 2.8 set, the oversized requests return 400 again. With the field removed, `spec.haproxyVersion` is empty and the effective version is `3.2`.

## Next steps

Clean up. Delete the second Ingress Controller, which also removes its router deployment, then delete the namespace.

```sh
oc delete -f manifests/02-ingresscontroller.yaml
oc delete namespace haproxy-demo
oc get ingresscontroller -n openshift-ingress-operator
```

```text
ingresscontroller.operator.openshift.io "haproxy-demo" deleted from openshift-ingress-operator namespace
namespace "haproxy-demo" deleted
NAME      AGE
default   2d1h
```

<!-- ev: default-untouched -->
Only `default` remains, and the console still answers with HTTP 200.

To keep HAProxy 2.8 across an update from OpenShift 4.22 to 5.0, Red Hat's procedure is to set `spec.haproxyVersion` to `2.8` on each Ingress Controller before the update. A version that the target release does not support blocks the update through a preflight check. [Red Hat: HAProxy version changes before a cluster update](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/updating_clusters/#update-preparing-haproxy-version_updating-cluster-prepare) The field also exists from OpenShift 4.22.11. [Red Hat: OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-networking_release-notes)

## Where these come from

- [OpenShift 5.0 release notes: networking](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes#ocp-release-notes-networking_release-notes)
- [HAProxy version changes before a cluster update (Red Hat OpenShift 5.0 docs)](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html-single/updating_clusters/#update-preparing-haproxy-version_updating-cluster-prepare)
- [HAProxy](https://haproxy.org/)
