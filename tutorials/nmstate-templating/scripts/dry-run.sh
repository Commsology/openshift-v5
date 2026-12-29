#!/usr/bin/env bash
# Resolve a templated NodeNetworkConfigurationPolicy against a node's current
# network state and print the state it would apply. Nothing is applied.
# Usage: dry-run.sh <policy.yaml> [gateway-to-use-instead-of-the-one-in-the-policy]
set -euo pipefail

policy=$1
gateway=${2:-}
node=${NODE:-$(oc get nodes -o jsonpath='{.items[0].metadata.name}')}
pod=$(oc -n openshift-nmstate get pods -l component=kubernetes-nmstate-handler \
  --field-selector "spec.nodeName=${node}" -o name | head -1)

oc get nodenetworkstate "$node" -o jsonpath='{.status.currentState}' \
  | oc -n openshift-nmstate exec -i "$pod" -- sh -c 'cat > /tmp/dry-run-state.json'

oc apply --dry-run=client -f "$policy" -o json \
  | python3 -c 'import json,sys; s=json.load(sys.stdin)["spec"]; print(json.dumps({k: s[k] for k in ("capture","desiredState") if k in s}))' \
  | { if [ -n "$gateway" ]; then sed -E "s/[0-9]+(\.[0-9]+){3}/${gateway}/g"; else cat; fi; } \
  | oc -n openshift-nmstate exec -i "$pod" -- sh -c 'cat > /tmp/dry-run-policy.json'

status=0
oc -n openshift-nmstate exec "$pod" -- \
  nmstatectl policy -q -c /tmp/dry-run-state.json /tmp/dry-run-policy.json || status=$?

oc -n openshift-nmstate exec "$pod" -- rm -f /tmp/dry-run-state.json /tmp/dry-run-policy.json
exit $status
