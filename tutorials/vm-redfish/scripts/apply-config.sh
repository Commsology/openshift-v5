#!/usr/bin/env bash
# Hash the password in $REDFISH_PASS_FILE with bcrypt and apply the Redfish config Secret.
# Prints nothing about the password or the hash.
set -euo pipefail
: "${REDFISH_PASS_FILE:?set REDFISH_PASS_FILE to a file that holds the password}"
here="$(cd "$(dirname "$0")" && pwd)"
hash="$(htpasswd -niB "" < "$REDFISH_PASS_FILE" | cut -d: -f2)"
case "$hash" in
  '$2'[aby]'$'*) ;;
  *) echo "htpasswd did not return a bcrypt hash" >&2; exit 1 ;;
esac
sed "s|__BCRYPT_HASH__|${hash}|" "$here/../manifests/03-redfish-config.yaml.tmpl" | oc apply -f -
