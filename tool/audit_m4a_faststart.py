#!/usr/bin/env python3
"""Read-only MP4/M4A top-level atom preflight; never hydrates dataless files."""
import argparse
import collections
import json
import os
import stat
import struct
from pathlib import Path

# Darwin SF_DATALESS; st_blocks is also checked before opening.
DATALESS = 0x40000000


def classify(path):
    try:
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode):
            return "not_regular"
        if getattr(info, "st_flags", 0) & DATALESS or not info.st_blocks:
            return "not_resident"
        size = info.st_size
        offset = 0
        atoms = {}
        with path.open("rb") as stream:
            for _ in range(4096):
                if offset + 8 > size:
                    break
                stream.seek(offset)
                header = stream.read(8)
                if len(header) != 8:
                    return "invalid_container"
                length, kind = struct.unpack(">I4s", header)
                minimum = 8
                if length == 1:
                    extra = stream.read(8)
                    if len(extra) != 8:
                        return "invalid_container"
                    length = struct.unpack(">Q", extra)[0]
                    minimum = 16
                if length == 0:
                    length = size - offset
                if kind == b"uuid":
                    minimum += 16
                if length < minimum or offset + length > size:
                    return "invalid_container"
                if kind in (b"moov", b"mdat"):
                    atoms.setdefault(kind, offset)
                if len(atoms) == 2:
                    return "faststart" if atoms[b"moov"] < atoms[b"mdat"] else "tail_moov"
                offset += length
        return "missing_moov_or_mdat"
    except (OSError, ValueError, struct.error):
        return "unreadable"


def audit(root):
    if root.is_file() or root.is_symlink():
        return collections.Counter([classify(root)])
    counts = collections.Counter()
    for folder, _, files in os.walk(root, followlinks=False):
        for name in files:
            if Path(name).suffix.lower() in {".m4a", ".mp4"}:
                counts[classify(Path(folder) / name)] += 1
    return counts


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("--strict", action="store_true",
                        help="fail publication preflight unless all inspected files are faststart")
    args = parser.parse_args()
    if not args.source.exists():
        parser.error("source does not exist")
    counts = audit(args.source)
    total = sum(counts.values())
    print(json.dumps({"total": total, "counts": dict(counts)}, indent=2))
    return 2 if args.strict and (total == 0 or counts["faststart"] != total) else 0


if __name__ == "__main__":
    raise SystemExit(main())
