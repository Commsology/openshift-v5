#!/bin/sh
# Lists the cluster objects that carry the autopilot's managed-by label, one per line.
oc get machineconfigs,persesdashboards.perses.dev,persesdatasources.perses.dev,prometheusrules.monitoring.coreos.com,servicemonitors.monitoring.coreos.com,services,serviceaccounts,daemonsets.apps,namespaces,clusterroles,clusterrolebindings,securitycontextconstraints.security.openshift.io,uiplugins.observability.openshift.io -A -l platform.kubevirt.io/managed-by=virt-platform-autopilot -o name | sort
