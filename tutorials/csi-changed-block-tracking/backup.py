#!/usr/bin/env python3
"""A small backup tool built on the SnapshotMetadata API.

  backup.py full NAMESPACE SNAPSHOT DEVICE        copy the allocated ranges of a snapshot to /backup/full.img
  backup.py incr NAMESPACE BASE_HANDLE SNAPSHOT DEVICE
                                                  copy the changed ranges to /backup/incr.bin
  backup.py restore DEVICE_OF_LATEST_SNAPSHOT     rebuild /backup/restored.img from both files and compare
"""
import hashlib
import importlib.util
import json
import os
import shutil
import struct
import sys

spec = importlib.util.spec_from_file_location("cbt_client", "/scripts/cbt-client.py")
cbt = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cbt)

FULL, INCR, RESTORED = "/backup/full.img", "/backup/incr.bin", "/backup/restored.img"


def copy_ranges(device, ranges, write):
    total = 0
    with open(device, "rb") as src:
        for offset, size in ranges:
            src.seek(offset)
            data = src.read(size)
            write(offset, data)
            total += len(data)
    return total


def full(namespace, snapshot, device):
    _, capacity, ranges = cbt.get_ranges("allocated", namespace, snapshot)
    with open(FULL, "wb") as out:
        out.truncate(capacity)
        def write(offset, data):
            out.seek(offset)
            out.write(data)
        total = copy_ranges(device, ranges, write)
    print(json.dumps({"backup": "full", "ranges": len(ranges), "bytes_read": total, "volume_bytes": capacity,
                      "bytes_allocated_on_disk": os.stat(FULL).st_blocks * 512}))


def incr(namespace, base_handle, snapshot, device):
    _, capacity, ranges = cbt.get_ranges("delta", namespace, base_handle, snapshot)
    with open(INCR, "wb") as out:
        def write(offset, data):
            out.write(struct.pack(">QQ", offset, len(data)) + data)
        total = copy_ranges(device, ranges, write)
    print(json.dumps({"backup": "incremental", "ranges": len(ranges), "bytes_read": total,
                      "volume_bytes": capacity, "file_bytes": os.stat(INCR).st_size}))


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        while chunk := f.read(8 << 20):
            digest.update(chunk)
    return digest.hexdigest()


def restore(device):
    shutil.copyfile(FULL, RESTORED)
    with open(RESTORED, "r+b") as out, open(INCR, "rb") as src:
        while header := src.read(16):
            offset, size = struct.unpack(">QQ", header)
            out.seek(offset)
            out.write(src.read(size))
    print(json.dumps({"restored_sha256": sha256(RESTORED), "latest_snapshot_sha256": sha256(device)}))


if __name__ == "__main__":
    {"full": full, "incr": incr, "restore": restore}[sys.argv[1]](*sys.argv[2:])
