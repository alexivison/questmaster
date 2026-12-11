#!/usr/bin/env python3
"""Lets a cached SwiftPM build skip the sources that did not change.

actions/checkout gives every file a fresh mtime, and SwiftPM treats a source whose mtime moved as
changed, so a restored app/.build would rebuild every one of our own modules. This keeps the
cache honest instead of trusting mtimes or commit times:

  record   after a build: write app/.build/source-mtimes.json, the git blob hash and the mtime of
           each tracked file under app/ as that build saw it. It travels inside the cache.
  restore  after a cache restore: give a tracked file its recorded mtime only when its blob hash
           equals the recorded one. A changed, added or unrecorded file keeps the fresh checkout
           mtime, which is newer than anything the cached build compiled, so SwiftPM rebuilds it
           whichever way it compares times. No manifest, or one that cannot be read, changes nothing.

Run from the repository root.
"""
import json
import os
import subprocess
import sys

ROOT = "app"
MANIFEST = os.path.join(ROOT, ".build", "source-mtimes.json")


def tracked_files():
    """Yield (path, blob hash of its content on disk) for each regular tracked file under ROOT."""
    listed = subprocess.run(
        ["git", "ls-files", "-s", "-z", "--", ROOT], check=True, capture_output=True
    ).stdout
    paths = []
    for entry in listed.split(b"\0"):
        if not entry:
            continue
        meta, path = entry.split(b"\t", 1)
        if meta.split()[0] in (b"120000", b"160000"):  # symlinks and submodules carry no source of ours
            continue
        paths.append(os.fsdecode(path))
    # Hash the files as they are, not as the index says: a file edited after checkout must not match.
    hashes = subprocess.run(
        ["git", "hash-object", "--stdin-paths"],
        input="".join(p + "\n" for p in paths).encode(),
        check=True,
        capture_output=True,
    ).stdout.decode().split()
    return zip(paths, hashes)


def record():
    manifest = {path: [blob, os.stat(path).st_mtime_ns] for path, blob in tracked_files()}
    os.makedirs(os.path.dirname(MANIFEST), exist_ok=True)
    with open(MANIFEST, "w") as f:
        json.dump(manifest, f)
    print(f"recorded the mtimes of {len(manifest)} files")


def restore():
    try:
        with open(MANIFEST) as f:
            manifest = json.load(f)
    except (OSError, ValueError) as err:
        print(f"no usable mtime manifest ({err}); every source keeps its checkout mtime")
        return
    same = changed = 0
    for path, blob in tracked_files():
        entry = manifest.get(path)
        if entry is not None and entry[0] == blob:
            os.utime(path, ns=(entry[1], entry[1]))
            same += 1
        else:
            changed += 1
    print(f"restored the mtime of {same} unchanged files; {changed} changed or new keep a fresh one")


if __name__ == "__main__" and sys.argv[1:] in (["record"], ["restore"]):
    {"record": record, "restore": restore}[sys.argv[1]]()
else:
    sys.exit("usage: swift-source-mtimes.py record|restore")
