#!/usr/bin/env bash
# Builds seed.iso, the cloud-init NoCloud seed for the guest. It creates the user "demo"
# with a dedicated SSH key ($STATE_DIR/guest) and the static address 192.168.100.10 and writes a marker file whose checksum the tutorial compares after the move.
set -euo pipefail
: "${STATE_DIR:?Set STATE_DIR to the folder you gave provision.sh}"
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"; trap 'rm -r "$WORK"' EXIT
[ -f "$STATE_DIR/guest" ] || ssh-keygen -q -t ed25519 -N '' -f "$STATE_DIR/guest" -C hyperv-guest
export SSH_PUB_KEY="$(cat "$STATE_DIR/guest.pub")"
envsubst < "$DIR/seed-user-data.yaml" > "$WORK/user-data"
printf 'instance-id: ubuntu-src\nlocal-hostname: ubuntu-src\n' > "$WORK/meta-data"
cat > "$WORK/network-config" <<'NET'
version: 2
ethernets:
  eth0:
    match: {name: "e*"}
    # On Hyper-V the NAT switch has no DHCP server, so the static address is used.
    # After migration the pod network gives the address by DHCP.
    # The default route through the NAT switch has a high metric, so the DHCP route wins after migration.
    dhcp4: true
    addresses: [192.168.100.10/24]
    routes:
      - {to: default, via: 192.168.100.1, metric: 500}
    nameservers: {addresses: [161.26.0.10, 161.26.0.11]}
NET
if command -v hdiutil >/dev/null; then
  hdiutil makehybrid -quiet -iso -joliet -default-volume-name cidata -o "$STATE_DIR/seed.iso" "$WORK"
else
  genisoimage -quiet -output "$STATE_DIR/seed.iso" -volid cidata -joliet -rock "$WORK/user-data" "$WORK/meta-data" "$WORK/network-config"
fi
ls -l "$STATE_DIR/seed.iso"
