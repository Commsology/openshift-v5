#!/bin/sh
# Lists the firing alerts that belong to the autopilot or to the logging forwarder.
oc exec -n openshift-monitoring prometheus-k8s-0 -c prometheus -- curl -s -G http://localhost:9090/api/v1/query \
  --data-urlencode 'query=ALERTS{alertstate="firing",alertname=~"VirtPlatform.*|ClusterLogForwarder.*"}' |
python3 -c '
import json, sys
for r in json.load(sys.stdin)["data"]["result"]:
    m = r["metric"]
    print(m["alertname"], m.get("severity", ""), m.get("kind", ""), m.get("name", ""))
'
