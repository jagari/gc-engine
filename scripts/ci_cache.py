#!/usr/bin/env python3
"""CI build cache for GC-Engine: rebuild only the components whose inputs changed.

  ci_cache.py outputs            -> $GITHUB_OUTPUT lines: "llvm_key" plus "<group>_key" and "<group>_paths"
  ci_cache.py plan [GROUP...]    -> the components to build, in manifest order; GROUP... are the cache
                                    groups restored (their out/<id> folders are in place)
  ci_cache.py keys               -> one "<id> <key>" line per component (for checking)

Cache groups hold the staged outputs of components that rarely change and take long to build. Wine is
not in one: dxmt builds against Wine's build tree, so Wine is always rebuilt, through ccache.

A component's key hashes everything that decides its output: its manifest entry, its patch files, the
builder scripts its steps call, build_gc_engine.sh, and (recursively) the keys of the components it depends
on, so a changed dependency rebuilds everything above it. Bump CACHE_EPOCH to drop every cached output
(for example after a toolchain change in the workflow).

A component restored from the cache only brings back out/<id>. A component whose steps read another
component's build tree ($GC_WORK/<other>/...: dxmt reads Wine's) needs that one rebuilt alongside it.
"""
import hashlib
import json
import re
import sys
from pathlib import Path

CACHE_EPOCH = "1"
HERE = Path(__file__).resolve().parent.parent
# LLVM keeps its own long-lived cache step in the workflow (it takes hours to build).
SEPARATELY_CACHED = {"llvm"}
GROUPS = {
    # Libraries Wine links against (gnutls and its crypto alone take about half an hour).
    "deps": ["freetype", "gmp", "nettle", "libtasn1", "gnutls", "ffmpeg", "gstreamer", "vulkan-loader"],
    # DirectX 12 pieces that do not depend on Wine.
    "vk": ["dxvk", "kosmickrisp"],
}


def load():
    return json.loads((HERE / "manifest.json").read_text())["components"]


def llvm_key(component):
    # Preserve existing key (64af8c813350fd28) while patches/llvm has no patch files and
    # CACHE_EPOCH == "1"; mix them in as soon as either changes.
    h = hashlib.sha256(json.dumps(component, sort_keys=True).encode())
    if CACHE_EPOCH != "1":
        h.update(f"\0epoch {CACHE_EPOCH}\n".encode())
    patch_dir = HERE / component["patchDir"]
    if patch_dir.is_dir():
        for p in sorted(patch_dir.iterdir()):
            if p.is_file() and not p.name.startswith("."):
                h.update(p.name.encode() + b"\0" + p.read_bytes())
    return h.hexdigest()[:16]


def compute_keys(components):
    by_id = {c["id"]: c for c in components}
    builder = (HERE / "build_gc_engine.sh").read_bytes()
    keys = {}

    def key(cid):
        if cid in keys:
            return keys[cid]
        c = by_id[cid]
        if cid in SEPARATELY_CACHED:
            keys[cid] = llvm_key(c)
            return keys[cid]
        h = hashlib.sha256()
        h.update(f"epoch {CACHE_EPOCH}\n".encode())
        h.update(json.dumps(c, sort_keys=True).encode())
        h.update(builder)
        patch_dir = HERE / c["patchDir"]
        if patch_dir.is_dir():
            for p in sorted(patch_dir.iterdir()):
                if p.is_file():
                    h.update(p.name.encode() + b"\0" + p.read_bytes())
        steps = " ".join(c.get("steps", []))
        for name in sorted(set(re.findall(r"scripts/([A-Za-z0-9_.-]+)", steps))):
            script = HERE / "scripts" / name
            if script.is_file():
                h.update(name.encode() + b"\0" + script.read_bytes())
        for dep in c.get("dependsOn", []):
            h.update(f"dep {dep} {key(dep)}\n".encode())
        keys[cid] = h.hexdigest()[:20]
        return keys[cid]

    for c in components:
        key(c["id"])
    return keys


def work_tree_needs(component):
    steps = " ".join(component.get("steps", []))
    return set(re.findall(r"\$\{?GC_WORK\}?/([A-Za-z0-9_-]+)", steps)) - {component["id"]}


def group_key(keys, group):
    h = hashlib.sha256(f"group {group}\n".encode())
    for cid in GROUPS[group]:
        h.update(f"{cid} {keys[cid]}\n".encode())
    return h.hexdigest()[:20]


def plan(components, restored_groups):
    """Components to build: every one not restored, plus the build trees those need."""
    by_id = {c["id"]: c for c in components}
    restored = {cid for g in restored_groups for cid in GROUPS[g]}
    build = {c["id"] for c in components if c["id"] not in restored and c["id"] not in SEPARATELY_CACHED}
    changed = True
    while changed:
        changed = False
        for cid in list(build):
            for need in work_tree_needs(by_id[cid]):
                if need not in build and need not in SEPARATELY_CACHED:
                    build.add(need)
                    changed = True
    return [c["id"] for c in components if c["id"] in build]


def main(argv):
    components = load()
    ids = {c["id"] for c in components}
    for group, members in GROUPS.items():
        unknown = set(members) - ids
        if unknown:
            print(f"cache group {group}: not in manifest.json: {sorted(unknown)}", file=sys.stderr)
            return 65
    keys = compute_keys(components)
    if argv[:1] == ["keys"]:
        for cid, k in keys.items():
            print(cid, k)
    elif argv[:1] == ["outputs"]:
        print(f"llvm_key={keys['llvm']}")
        for group, members in GROUPS.items():
            print(f"{group}_key={group_key(keys, group)}")
            print(f"{group}_paths<<GC_PATHS")
            for cid in members:
                print(f"out/{cid}")
            print("GC_PATHS")
    elif argv[:1] == ["plan"]:
        unknown = set(argv[1:]) - set(GROUPS)
        if unknown:
            print(f"unknown cache group: {sorted(unknown)}", file=sys.stderr)
            return 64
        print(" ".join(plan(components, set(argv[1:]))))
    else:
        print(__doc__, file=sys.stderr)
        return 64
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
