#!/bin/sh
# Usage: watch-scratch.sh NAMESPACE DATAVOLUME
# CDI names the scratch PVC prime-<uid>-scratch, so the script finds it by the
# suffix -scratch. It polls once a second for up to 10 minutes, prints the
# class, access mode and size of the scratch PVC, then waits for DATAVOLUME.
ns=$1
dv=$2
i=0
while [ "$i" -lt 600 ]; do
  pvc=$(oc get pvc -n "$ns" -o name 2>/dev/null | grep -- '-scratch$' | head -1)
  if [ -n "$pvc" ]; then
    echo "scratch $pvc: $(oc get "$pvc" -n "$ns" -o jsonpath='{.spec.storageClassName} {.spec.accessModes[0]} {.spec.resources.requests.storage}')"
    exec oc wait "dv/$dv" -n "$ns" --for=jsonpath='{.status.phase}'=Succeeded --timeout=900s
  fi
  i=$((i + 1))
  sleep 1
done
echo "no scratch PVC seen in $ns after 10 minutes"
exit 1
