#!/usr/bin/env python3
"""Call the CSI SnapshotMetadata gRPC service of a driver and print the block ranges.

Usage:
  cbt-client.py allocated NAMESPACE SNAPSHOT
  cbt-client.py delta NAMESPACE BASE_SNAPSHOT_HANDLE TARGET_SNAPSHOT

Uses only the Python standard library and curl. The token is the audience-scoped
service account token that the pod mounts at /var/run/secrets/cbt/token.
"""
import json
import subprocess
import sys

SERVICE = "https://csi-snapshot-metadata.openshift-storage.svc:6443/snapshotmetadata.SnapshotMetadata/"
CA = "/var/run/secrets/kubernetes.io/serviceaccount/service-ca.crt"
TOKEN = "/var/run/secrets/cbt/token"


def varint(n):
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            return bytes(out)


def string_field(num, value):
    data = value.encode()
    return varint((num << 3) | 2) + varint(len(data)) + data


def int_field(num, value):
    return varint((num << 3) | 0) + varint(value)


def read_varint(buf, pos):
    shift = result = 0
    while True:
        b = buf[pos]
        pos += 1
        result |= (b & 0x7F) << shift
        if not b & 0x80:
            return result, pos
        shift += 7


def parse_fields(buf):
    pos = 0
    while pos < len(buf):
        key, pos = read_varint(buf, pos)
        num, wire = key >> 3, key & 7
        if wire == 0:
            value, pos = read_varint(buf, pos)
        elif wire == 2:
            length, pos = read_varint(buf, pos)
            value = buf[pos:pos + length]
            pos += length
        else:
            raise ValueError("unexpected wire type %d" % wire)
        yield num, value


def call(method, message):
    frame = b"\x00" + len(message).to_bytes(4, "big") + message
    proc = subprocess.run(
        ["curl", "-s", "--max-time", "60", "--http2-prior-knowledge", "--cacert", CA,
         "-D", "/dev/stderr", "-H", "content-type: application/grpc", "-H", "te: trailers",
         "--data-binary", "@-", SERVICE + method],
        input=frame, capture_output=True, check=True)
    status = [l for l in proc.stderr.decode().splitlines() if l.lower().startswith(("grpc-status", "grpc-message"))]
    body, pos, ranges, capacity = proc.stdout, 0, [], 0
    while pos < len(body):
        length = int.from_bytes(body[pos + 1:pos + 5], "big")
        msg = body[pos + 5:pos + 5 + length]
        pos += 5 + length
        for num, value in parse_fields(msg):
            if num == 2:
                capacity = value
            elif num == 3:
                fields = dict(parse_fields(value))
                ranges.append((fields.get(1, 0), fields.get(2, 0)))
    return status, capacity, ranges


def get_ranges(mode, namespace, first, second=None):
    """Return (method, volume capacity, [(offset, size), ...]) for one snapshot or a delta."""
    token = open(TOKEN).read().strip()
    if mode == "allocated":
        message = (string_field(1, token) + string_field(2, namespace) +
                   string_field(3, first) + int_field(4, 0))
        method = "GetMetadataAllocated"
    else:
        message = (string_field(1, token) + string_field(2, namespace) +
                   string_field(3, first) + string_field(4, second) + int_field(5, 0))
        method = "GetMetadataDelta"
    _, capacity, ranges = call(method, message)
    return method, capacity, ranges


def main():
    method, capacity, ranges = get_ranges(*sys.argv[1:])
    print(json.dumps({"method": method, "volume_capacity_bytes": capacity,
                      "ranges": len(ranges), "bytes": sum(r[1] for r in ranges)}))
    for offset, size in ranges:
        print("offset=%d (%d MiB) size=%d (%d MiB)" % (offset, offset >> 20, size, size >> 20))


if __name__ == "__main__":
    main()
