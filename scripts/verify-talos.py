#!/usr/bin/env python3
"""Verify the Mac ICHOR input for both linkers before building NEKYIA."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys

# Pin the Mac renderer separately. The profiled Blood library and header are unchanged.
RENDERER = "174973f5ce8290b71b29e5a359758dd524f9f456"
ICHOR = "e80ecc64ab2ec77d4d0276e3eb8cbdb2e61ea174"
BLOOD_SOURCES = "83fd8af2ed6e86b498df01631a349381d9e42af6a9151ccc5954a8e733c77051"
COMPILER = "1f1b1f47ebc0adcb3da33d1de0a8c148f5c553c5904c7bca100c6ecc3c4a1acd"
HEADER = "2f4076308e766f100dd6734693681ec5a0ae19c922a567516e9c4ced2594ee63"
ARCHIVE = "4213284c93f4403c14db3e4bbd0b3f3d6836aba59aaf6b29c40033d23ed17ddf"


def require(ok, reason):
    if not ok:
        raise ValueError(reason)


def digest(path):
    require(path.is_file() and not path.is_symlink(), f"Missing or linked {path.name}")
    return hashlib.sha256(path.read_bytes()).hexdigest()


def source_digest(core):
    result = hashlib.sha256()
    for path in sorted(core.glob("*.blood")):
        require(path.is_file() and not path.is_symlink(), "Invalid Blood source")
        data = path.read_bytes()
        result.update(path.name.encode() + b"\0" + data + b"\0")
    return result.hexdigest()


def verify(core, rc):
    require(os.uname().sysname == "Darwin" and os.uname().machine == "arm64",
            "This TALOS candidate is for Apple silicon")
    source = rc / "manifest.json"
    require(source.is_file() and not source.is_symlink(), "Missing or linked manifest.json")
    manifest = json.loads(source.read_bytes())
    require(isinstance(manifest, dict) and manifest.get("talos") == "0.5.0"
            and manifest.get("compiler_sha256") == COMPILER, "Expected TALOS 0.5.0")
    require(manifest.get("ichor") == ICHOR, "Wrong ICHOR version in the TALOS manifest")
    git = ["git", "-C", str(core)]
    require(subprocess.check_output(git + ["rev-parse", "HEAD"], text=True).strip() == RENDERER,
            "Select ICHOR at " + RENDERER)
    require(not subprocess.check_output(git + ["status", "--porcelain", "--", "*.blood", "Makefile", "macos"]),
            "Use a clean ICHOR checkout for the TALOS build")
    require(source_digest(core) == BLOOD_SOURCES, "Unexpected ICHOR Blood sources")
    require(digest(rc / "ichor.h") == HEADER == digest(core / "build" / "ichor.h"),
            "The ICHOR and TALOS headers do not match the pinned ABI")
    # Independent profiling runs can produce different machine code. Require
    # an explicit local pin for such a build, separate from the RC directory.
    expected = os.environ.get("NEKYIA_TALOS_SHA256", ARCHIVE)
    require(digest(rc / "libichor.a") == expected, "Unexpected TALOS libichor.a SHA-256")
    require(expected != digest(core / "build" / "libichor.a"),
            "TALOS and the stock ICHOR archive must be distinct")
    print(expected)


if __name__ == "__main__":
    try:
        verify(Path(sys.argv[1]), Path(sys.argv[2]))
    except (ValueError, OSError, subprocess.CalledProcessError) as exc:
        sys.exit(f"TALOS verification failed: {exc}")
