#!/usr/bin/env bash
# Prints the state of the MTV-owned vddk build config and image stream, for a before and after comparison.
# The build counter is printed on its own line because a build raises it for good.
set -euo pipefail
N=openshift-mtv
echo "build-counter: $(oc get bc/vddk -n $N -o jsonpath='{.status.lastVersion}')"
echo "bc-spec-sha: $(oc get bc/vddk -n $N -o jsonpath='{.spec}' | shasum -a 256 | cut -d' ' -f1)"
echo "is-spec-tags: $(oc get is/vddk -n $N -o jsonpath='{.spec.tags}')"
echo "is-status-tags: $(oc get is/vddk -n $N -o jsonpath='{.status.tags}')"
echo "builds: $(oc get build -n $N -l openshift.io/build-config.name=vddk -o name | tr '\n' ' ')"
echo "image-streams: $(oc get is -n $N -o name | sort | tr '\n' ' ')"
echo "feature_copy_appliance: $(oc get forkliftcontroller forklift-controller -n $N -o jsonpath='{.spec.feature_copy_appliance}')"
