#!/usr/bin/env python3
"""Writes gc-engine.json for a release: what each archive installs and its checksum.

GameChannel downloads this file first, then each archive, verifies sha256 and size, and extracts it to
Engines/<installDir>/<name> (the same layout as `build_gc_engine.sh --install`).
"""
import argparse, datetime, hashlib, json, os

HERE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KINDS = {"wine": "wine", "dxmt": "dxmt", "vkd3d": "vkd3d"}
# Per-component minimum macOS (KosmicKrisp needs Metal 4); the engine itself runs on 14+.
MIN_MACOS = {"vkd3d": "26.0"}

def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tag", required=True)
    ap.add_argument("--commit", required=True)
    ap.add_argument("--dist", required=True)
    ap.add_argument("--components", default="wine,dxmt",
                    help="ids in this file. gc-engine.json keeps wine,dxmt: GameChannel 0.4 and older reject a whole "
                         "file that names a kind they do not know, so newer kinds (vkd3d) get their own file.")
    args = ap.parse_args()
    manifest = json.load(open(os.path.join(HERE, "manifest.json")))
    components = []
    for c in manifest["components"]:
        if c["id"] not in KINDS or c["id"] not in args.components.split(","):
            continue
        name = f"gc-engine-{c['id']}-{args.tag}.tar.xz"
        path = os.path.join(args.dist, name)
        components.append({
            "id": c["id"],
            "kind": KINDS[c["id"]],
            "version": c.get("version") or c.get("ref", ""),
            "installDir": c["install"]["dir"],
            "name": c["install"]["name"],
            "file": name,
            "size": os.path.getsize(path),
            "sha256": sha256(path),
            **({"minimumMacOS": MIN_MACOS[c["id"]]} if c["id"] in MIN_MACOS else {}),
        })
    json.dump({
        "schema": 1,
        "tag": args.tag,
        "commit": args.commit,
        "built": datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="seconds"),
        "minimumMacOS": "14.0",
        "components": components,
    }, os.sys.stdout, indent=2)
    print()

if __name__ == "__main__":
    main()
