#!/usr/bin/env bash
# GC-Engine builder: fetch pinned upstreams, apply patchsets, build, stage, and install.
#   ./EngineBuilder/build_gc_engine.sh [--check|--apply|--install] [--manifest FILE] [component...]
#     (default)  dry run: print every command, change nothing
#     --check    toolchain preflight only (exit 2 if anything is missing)
#     --apply    fetch + patch + build + stage into out/<component>
#     --install  APFS-clone staged outputs into GameChannel's managed Engines dir
#                (Engines/Wine/<name>, Engines/Graphics/<kind>-<name>) so "로컬 탐색" registers them
# Env: GC_ENGINE_WORK_DIR, GC_ENGINE_OUT_DIR, GC_ENGINE_INSTALL_ROOT, GC_JOBS
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
MANIFEST="$HERE/manifest.json"
WORK_DIR="${GC_ENGINE_WORK_DIR:-$HERE/.work}"
OUT_DIR="${GC_ENGINE_OUT_DIR:-$HERE/out}"
INSTALL_ROOT="${GC_ENGINE_INSTALL_ROOT:-$HOME/Library/Application Support/GameChannel/Engines}"
JOBS="${GC_JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"
MODE=dry
COMPONENTS=()

while [ $# -gt 0 ]; do
    case "$1" in
        --apply) MODE=apply ;;
        --check) MODE=check ;;
        --install) MODE=install ;;
        --manifest) MANIFEST="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"; shift ;;
        -h|--help) sed -n 2,9p "$0"; exit 0 ;;
        -*) echo "unknown option: $1" >&2; exit 64 ;;
        *) COMPONENTS+=("$1") ;;
    esac
    shift
done
MANIFEST_DIR="$(dirname "$MANIFEST")"

command -v python3 >/dev/null || { echo "python3 is required" >&2; exit 1; }

# Prefer Homebrew bison/flex (macOS ships bison 2.3; Wine needs >= 3).
for p in /opt/homebrew/opt/bison/bin /opt/homebrew/opt/flex/bin /usr/local/opt/bison/bin; do
    [ -d "$p" ] && PATH="$p:$PATH"
done
export PATH

# Fields: id, repo, ref, patchDir, requires (space), steps (\x1f), installDir, installName,
#         archiveURL, archiveSHA256 — separated by \x1e. A component has either repo+ref or an archive.
manifest_rows() {
    python3 -I - "$MANIFEST" <<'PY'
import json, sys
for c in json.load(open(sys.argv[1]))["components"]:
    inst = c.get("install") or {}
    print("\x1e".join([
        c["id"], c.get("repo", ""), c.get("ref", ""), c["patchDir"],
        " ".join(c.get("requires", [])),
        "\x1f".join(c.get("steps", [])),
        inst.get("dir", ""), inst.get("name", ""),
        (c.get("archive") or {}).get("url", ""), (c.get("archive") or {}).get("sha256", ""),
    ]))
PY
}

selected() {
    [ "${#COMPONENTS[@]}" -eq 0 ] && return 0
    local c
    for c in "${COMPONENTS[@]}"; do [ "$c" = "$1" ] && return 0; done
    return 1
}

missing_tools() {
    local tool out=()
    for tool in $1; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            out+=("$tool")
        elif [ "$tool" = xcrun ]; then
            # Xcode 26+ ships the Metal compiler as a separate component.
            xcrun metal --version >/dev/null 2>&1 \
                || out+=("metal-toolchain(xcodebuild -downloadComponent MetalToolchain)")
        elif [ "$tool" = bison ]; then
            local major
            major="$(bison --version | head -1 | sed -E 's/.* ([0-9]+)\..*/\1/')"
            [ "${major:-0}" -ge 3 ] || out+=("bison>=3")
        fi
    done
    echo "${out[*]:-}"
}

say() { printf '%s\n' "$*"; }
verify_sha256() { [ "$(shasum -a 256 "$1" | cut -d' ' -f1)" = "$2" ]; }
run() {
    if [ "$MODE" = apply ]; then "$@"; else say "  [dry-run] $*"; fi
}

MISSING_ANY=0
while IFS=$'\x1e' read -r id repo ref patch_dir requires steps install_dir install_name archive_url archive_sha; do
    selected "$id" || continue
    src="$WORK_DIR/$id/src"
    build="$WORK_DIR/$id/build"
    prefix="$OUT_DIR/$id"
    say "==> $id @ ${ref:-$(basename "$archive_url")}"

    missing="$(missing_tools "$requires")"
    if [ -n "$missing" ]; then
        say "  missing tools: $missing"
        MISSING_ANY=1
    fi

    case "$MODE" in
        check) continue ;;
        install)
            if [ -z "$install_dir" ]; then say "  (build-time only, not installed)"; continue; fi
            [ -d "$prefix" ] || { say "  no staged output at $prefix — run --apply first" >&2; exit 3; }
            dest="$INSTALL_ROOT/$install_dir/$install_name"
            mkdir -p "$INSTALL_ROOT/$install_dir"
            rm -rf "$dest"
            # APFS clonefile() copy: instant and space-free on the same volume.
            cp -cR "$prefix" "$dest" 2>/dev/null || cp -R "$prefix" "$dest"
            say "  installed -> $dest"
            continue ;;
        apply)
            if [ -n "$missing" ]; then say "  aborting: install the missing tools first" >&2; exit 2; fi ;;
    esac

    if [ -n "$archive_url" ]; then
        # Release tarball pinned by SHA-256; re-extracted on every --apply so the tree is pristine.
        tarball="$WORK_DIR/$id/$(basename "$archive_url")"
        if [ "$MODE" = apply ] && [ -f "$tarball" ] && ! verify_sha256 "$tarball" "$archive_sha"; then
            rm -f "$tarball"
        fi
        run mkdir -p "$WORK_DIR/$id"
        if [ "$MODE" != apply ] || [ ! -f "$tarball" ]; then
            run curl -fsSL --retry 3 -o "$tarball" "$archive_url"
        fi
        if [ "$MODE" = apply ] && ! verify_sha256 "$tarball" "$archive_sha"; then
            say "  checksum mismatch for $tarball (expected $archive_sha)" >&2
            exit 4
        fi
        run rm -rf "$src"
        run mkdir -p "$src"
        run tar -xf "$tarball" -C "$src" --strip-components 1
    elif [ ! -d "$src/.git" ]; then
        run mkdir -p "$(dirname "$src")"
        if [[ "$ref" =~ ^[0-9a-f]{40}$ ]]; then
            # A commit pin (repos without tags): fetch exactly that commit.
            run git init -q "$src"
            run git -C "$src" fetch --depth 1 "$repo" "$ref"
            run git -C "$src" checkout -q --detach FETCH_HEAD
            run git -C "$src" remote add origin "$repo"
        else
            run git clone --depth 1 --branch "$ref" "$repo" "$src"
        fi
    else
        run git -C "$src" fetch --depth 1 --force origin "$ref"
        run git -C "$src" checkout --force FETCH_HEAD
        run git -C "$src" clean -fdq
    fi

    [ -n "$archive_url" ] || run git -C "$src" submodule update --init --recursive --depth 1

    shopt -s nullglob
    for patch in "$MANIFEST_DIR/$patch_dir"/*.patch; do
        say "  patch: $(basename "$patch")"
        if [ -n "$archive_url" ]; then
            run patch -d "$src" -p1 --forward --input "$patch"
        else
            run git -C "$src" apply --3way "$patch"
        fi
    done
    shopt -u nullglob

    run mkdir -p "$prefix"
    IFS=$'\x1f' read -r -a step_list <<< "$steps"
    for step in "${step_list[@]}"; do
        [ -n "$step" ] || continue
        if [ "$MODE" = apply ]; then
            say "  step: $step"
            (cd "$src" && GC_SRC="$src" GC_BUILD="$build" GC_PREFIX="$prefix" GC_WORK="$WORK_DIR" \
                GC_OUT="$OUT_DIR" GC_JOBS="$JOBS" GC_BUILDER="$HERE" bash -euo pipefail -c "$step")
        else
            say "  [dry-run] step: $step"
        fi
    done
    say "  staged -> $prefix"
done < <(manifest_rows)

case "$MODE" in
    dry) say "Dry run only. --check for preflight, --apply to build, --install to register." ;;
    check) [ "$MISSING_ANY" -eq 0 ] && say "Toolchain OK." || { say "Toolchain incomplete."; exit 2; } ;;
esac
