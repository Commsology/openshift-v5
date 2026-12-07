#!/bin/sh
# Usage: probe.sh <namespace> <deployment> <router-port>
# Sends three requests to the demo route on one router pod and prints the HTTP
# status of each. Each request gets its own port-forward, because a forward can
# close after an oversized request.
set -eu
ns=$1; deploy=$2; port=$3
host=web.shard.sno-v5.ibmcloud.private
local_port=18080

long_path=$(head -c 40000 /dev/zero | tr '\0' a)
long_header=$(head -c 40000 /dev/zero | tr '\0' b)

# request <label> <curl arguments...>: start a forward, wait until the local
# port answers, send the request, stop the forward.
request() {
  label=$1; shift
  oc port-forward -n "$ns" "deploy/$deploy" "$local_port:$port" >/dev/null 2>&1 &
  pf=$!
  for _ in $(seq 1 30); do
    nc -z 127.0.0.1 "$local_port" 2>/dev/null && break
    sleep 1
  done
  printf '%s' "$label"
  curl -s -o /dev/null -w '%{http_code}\n' -H "Host: $host" "$@" || true
  kill "$pf" 2>/dev/null || true
  wait "$pf" 2>/dev/null || true
}

request 'normal request:    ' "http://127.0.0.1:$local_port/"
request 'oversized URI:     ' "http://127.0.0.1:$local_port/$long_path"
request 'oversized header:  ' -H "X-Padding: $long_header" "http://127.0.0.1:$local_port/"
