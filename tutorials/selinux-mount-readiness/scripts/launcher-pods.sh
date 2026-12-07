#!/usr/bin/env bash
# List every VM launcher pod with its SELinux options and the volumes it mounts as files or blocks.
set -euo pipefail
oc get pods -A -l kubevirt.io=virt-launcher -o json | python3 -c '
import json, subprocess, sys
pods = json.load(sys.stdin)["items"]
if not pods:
    print("no launcher pods")
for p in pods:
    ns, name = p["metadata"]["namespace"], p["metadata"]["name"]
    sc = p["spec"].get("securityContext", {})
    ctr = [c.get("securityContext", {}).get("seLinuxOptions") for c in p["spec"]["containers"]]
    print(f"{ns}/{name}")
    print("  scc:", p["metadata"]["annotations"].get("openshift.io/scc"))
    print("  pod seLinuxOptions:", sc.get("seLinuxOptions"), " container seLinuxOptions:", ctr)
    print("  seLinuxChangePolicy:", sc.get("seLinuxChangePolicy"))
    for v in p["spec"]["volumes"]:
        claim = v.get("persistentVolumeClaim", {}).get("claimName")
        if claim:
            out = subprocess.run(["oc", "-n", ns, "get", "pvc", claim, "-o",
                "jsonpath={.spec.volumeMode} {.spec.accessModes} {.spec.storageClassName}"],
                capture_output=True, text=True).stdout
            print("  volume %s: pvc %s: %s" % (v["name"], claim, out))
'
