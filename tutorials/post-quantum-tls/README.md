# Check post-quantum TLS key exchange in OpenShift 5

<!-- evidence: executed where=sno-v5 date=2026-11-12 -->

Check which TLS key exchange groups the OpenShift 5 API server and ingress offer, and show that ML-KEM is negotiated and classical clients still connect.

Time: 10 minutes

By the end of this tutorial you will have:

- a check that your OpenSSL build supports ML-KEM hybrid groups;
- the TLS security profile settings of the API server and the default ingress controller;
- a negotiated `X25519MLKEM768` group with the API server and with the ingress router, read from the output;
- the group that a classical-only client negotiates;
- the list of groups the router is configured to offer.

![Your workstation connects to the API server and to the router-default HAProxy router inside your cluster. Arrow 1 offers the hybrid group to the API server, arrow 2 offers only the classical group to the API server, and arrow 3 offers the hybrid group to the router. The API server has a TLS security profile with a minimum of TLS 1.2, and the router has the ROUTER_CURVES setting.](images/post-quantum-tls.drawio.svg)

[Download the diagram](images/post-quantum-tls.drawio.svg) to open and edit it in draw.io.

This page changes nothing in the cluster. Numbered arrows are the connections that the steps make, and grey labels are already there.

1. Step 3 offers the hybrid group `X25519MLKEM768` to the API server, which negotiates it.
2. Step 4 offers only the classical group `X25519` to the API server, which accepts it.
3. Step 5 offers the hybrid group to the console and OAuth routes, which the router serves. The router negotiates it.

## Terms used in this page

- **ML-KEM**: Module-Lattice-Based Key-Encapsulation Mechanism. A key exchange method designed to resist attack by a quantum computer. NIST standardised it as FIPS 203.
- **Hybrid key exchange**: a key exchange that runs a classical group and ML-KEM together and combines both secrets. `X25519MLKEM768` combines X25519 with ML-KEM-768.
- **Group**: the TLS 1.3 name for a key exchange method, such as `X25519` or `X25519MLKEM768`. The client offers groups and the server picks one.
- **TLS security profile**: an OpenShift setting (Old, Intermediate, Modern or Custom) that sets the minimum TLS version, the ciphers and the groups a platform component accepts.
- **Go-based TLS server**: a server built on Go's `crypto/tls` package. The API server is one. The ingress router is HAProxy, which is not written in Go.

## Before you begin

You need:

- Access to a cluster running OpenShift 5.0 or later, and `oc` logged in as a user who can read `apiserver`, `kubeapiserver` and `ingresscontroller` resources.
- Network access to the cluster's API server and `*.apps` routes from your workstation.
- OpenSSL 3.5 or later. OpenSSL 3.5 is the first release that supports ML-KEM groups. Step 1 checks your build.

`<CLUSTER_DOMAIN>` is your cluster's base domain, the part of the API address after `api.`. Replace it in the commands in steps 3 to 6.

## Step 1: Check that OpenSSL supports ML-KEM groups

Set `OPENSSL` to the path of an OpenSSL 3.5 or later binary, then list the groups it supports and keep the ML-KEM ones. The path in the command is where Homebrew installs OpenSSL on macOS. On another system, use the path of your own OpenSSL 3.5 or later binary.

Steps 3 to 6 use the `OPENSSL` variable, so run them in the same terminal as this step.

```sh
export OPENSSL=/opt/homebrew/bin/openssl
$OPENSSL version && $OPENSSL list -tls-groups | tr ':' '\n' | grep MLKEM
```

```text
OpenSSL 4.1.0 23 Oct 2026 (Library: OpenSSL 4.1.0 23 Oct 2026)
MLKEM512
MLKEM768
MLKEM1024
SecP256r1MLKEM768
X25519MLKEM768
SecP384r1MLKEM1024
curveSM2MLKEM768
```

The output shows the version and a list that includes `X25519MLKEM768`. If the list is empty or the command fails, the binary is older than 3.5. An OpenSSL 3.3.2 binary rejects the group name when it is used in step 3.

<!-- ev: openssl-version -->

## Step 2: Read the cluster's TLS security profiles

Read the profile type on the API server, the minimum TLS version the API server serves, and the profile the default ingress controller applies.

```sh
oc get apiserver cluster -o jsonpath='apiserver profile type: {.spec.tlsSecurityProfile.type}{"\n"}'; \
oc get kubeapiserver cluster -o jsonpath='kube-apiserver minTLSVersion: {.spec.observedConfig.servingInfo.minTLSVersion}{"\n"}'; \
oc get ingresscontroller default -n openshift-ingress-operator -o jsonpath='ingress minTLSVersion: {.status.tlsProfile.minTLSVersion}{"\n"}'
```

```text
apiserver profile type: 
kube-apiserver minTLSVersion: VersionTLS12
ingress minTLSVersion: VersionTLS12
```

An empty profile type means the cluster has no profile set on the API server. The field description in the cluster's API says that when the profile is omitted the current default is the Intermediate profile. Both servers accept TLS 1.2 and later.

<!-- ev: tls-profiles -->

## Step 3: Offer only a hybrid group to the API server

Connect to the API server and offer only `X25519MLKEM768`. The handshake fails if the server does not support the group.

```sh
echo | $OPENSSL s_client -connect api.<CLUSTER_DOMAIN>:6443 -groups X25519MLKEM768 -brief 2>&1 | grep -E 'Protocol version|Negotiated TLS1.3 group|Peer Temp Key'
```

```text
Protocol version: TLSv1.3
Negotiated TLS1.3 group: X25519MLKEM768
```

The output shows `Protocol version: TLSv1.3` and `Negotiated TLS1.3 group: X25519MLKEM768`.

<!-- ev: api-mlkem -->

## Step 4: Connect with a classical-only client

Offer only `X25519`, which has no post-quantum part.

```sh
echo | $OPENSSL s_client -connect api.<CLUSTER_DOMAIN>:6443 -groups X25519 -brief 2>&1 | grep -E 'Protocol version|Negotiated TLS1.3 group|Peer Temp Key'
```

```text
Protocol version: TLSv1.3
Peer Temp Key: X25519, 253 bits
```

The connection completes. The output shows `Peer Temp Key: X25519`. The API server serves classical clients as well as hybrid ones.

<!-- ev: api-classical -->

## Step 5: Offer the hybrid group to the ingress router

The console and OAuth routes are served by the ingress router, which runs HAProxy. Offer `X25519MLKEM768` to both.

```sh
for h in console-openshift-console oauth-openshift; do echo "$h"; echo | $OPENSSL s_client -connect $h.apps.<CLUSTER_DOMAIN>:443 -groups X25519MLKEM768 -brief 2>&1 | grep -E 'Protocol version|Negotiated TLS1.3 group'; done
```

```text
console-openshift-console
Protocol version: TLSv1.3
Negotiated TLS1.3 group: X25519MLKEM768
oauth-openshift
Protocol version: TLSv1.3
Negotiated TLS1.3 group: X25519MLKEM768
```

The output shows `Negotiated TLS1.3 group: X25519MLKEM768` for both hosts.

<!-- ev: ingress-mlkem -->

## Step 6: Try other groups

Offer one other hybrid group, `SecP256r1MLKEM768`, and then `MLKEM768` on its own, which is ML-KEM without a classical part.

```sh
for g in SecP256r1MLKEM768 MLKEM768; do echo "group $g"; echo | $OPENSSL s_client -connect api.<CLUSTER_DOMAIN>:6443 -groups $g -brief 2>&1 | grep -E 'Negotiated TLS1.3 group|alert'; done
```

```text
group SecP256r1MLKEM768
Negotiated TLS1.3 group: SecP256r1MLKEM768
group MLKEM768
80619BF201000000:error:0A000410:SSL routines:ssl3_read_bytes:tls alert handshake failure:ssl/record/rec_layer_s3.c:910:SSL alert number 40
```

The API server negotiated `SecP256r1MLKEM768`. It refused `MLKEM768` on its own with a `handshake failure` alert. Go's `crypto/tls` package lists `SecP256r1MLKEM768` among its default groups from Go 1.26 ([Go crypto/tls documentation](https://pkg.go.dev/crypto/tls#CurveID)).

<!-- ev: api-other-groups -->
<!-- ev: go-defaults -->

## Step 7: Read the groups the router offers

The router reads its groups from the `ROUTER_CURVES` environment variable.

```sh
oc get deploy router-default -n openshift-ingress -o jsonpath='{.spec.template.spec.containers[0].env[?(@.name=="ROUTER_CURVES")].value}{"\n"}'
```

```text
X25519MLKEM768:X25519:secp256r1:secp384r1
```

The output lists `X25519MLKEM768`, `X25519`, `secp256r1` and `secp384r1`, in that order. These are the four groups that the Intermediate profile's field description in the cluster's API lists.

<!-- ev: router-curves -->
<!-- ev: profile-groups -->

## Next steps

This tutorial made no change to the cluster, so no clean-up is needed. To remove the shell variable, run `unset OPENSSL`.

- Read how the TLS security profile treats the groups list: [openshift-docs pull request 122288](https://github.com/openshift/openshift-docs/pull/122288) adds the key exchange groups section to the TLS profiles documentation.
- Read about the Go setting that controls the default group list: [Go 1.24 release notes, crypto/tls](https://go.dev/doc/go1.24).

## Where these come from

- [OpenShift 5.0 release notes](https://docs.redhat.com/en/documentation/openshift_container_platform/5.0/html/release_notes/ocp-5-0-release-notes)
- [openshift-docs pull request 122288: key exchange groups in the TLS profiles documentation](https://github.com/openshift/openshift-docs/pull/122288)
- [Go 1.24 release notes: crypto/tls](https://go.dev/doc/go1.24)
- [Go crypto/tls documentation: CurveID](https://pkg.go.dev/crypto/tls#CurveID)
