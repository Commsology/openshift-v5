#!/bin/bash
# Asks what the autopilot service account may do.
SA=system:serviceaccount:openshift-cnv:virt-platform-autopilot
for q in "bind clusterroles/collect-application-logs" \
         "create subscriptions.operators.coreos.com -n openshift-logging" \
         "create machineconfigurations.operator.openshift.io" \
         "create machineconfigs.machineconfiguration.openshift.io" \
         "create daemonsets.apps -n openshift-cnv"; do
  printf '%-68s %s\n' "$q" "$(oc auth can-i $q --as=$SA 2>/dev/null)"
done
