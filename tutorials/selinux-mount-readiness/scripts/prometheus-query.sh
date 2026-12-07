#!/usr/bin/env bash
# Run one PromQL query against the in-cluster Prometheus and print the result as JSON.
# Usage: prometheus-query.sh '<promql>'
set -euo pipefail
oc -n openshift-monitoring exec -c prometheus prometheus-k8s-0 -- \
  curl -s --get 'http://localhost:9090/api/v1/query' --data-urlencode "query=$1"
