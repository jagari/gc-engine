#!/usr/bin/env bash
# Make the dylibs bundled in <wine>/lib relocatable:
#   - install names that point into the build tree become @rpath/<name>
#   - dependencies that point into the build tree become @loader_path/<name>
# Wine dlopens them by soname (libgnutls.30.dylib, libfreetype.6.dylib) through
# DYLD_FALLBACK_LIBRARY_PATH=<wine>/lib, so they must not reference the build output dir.
#   relocate_dylibs.sh <lib dir> <build output root>
set -euo pipefail
LIB_DIR="$1"
OUT_ROOT="$2"

shopt -s nullglob
for f in "$LIB_DIR"/*.dylib; do
    [ -L "$f" ] && continue
    changed=0
    id="$(otool -D "$f" | sed -n 2p)"
    case "$id" in
        "$OUT_ROOT"/*) install_name_tool -id "@rpath/$(basename "$id")" "$f"; changed=1 ;;
    esac
    while read -r dep; do
        case "$dep" in
            "$OUT_ROOT"/*)
                [ "$dep" = "$id" ] && continue
                install_name_tool -change "$dep" "@loader_path/$(basename "$dep")" "$f"
                changed=1 ;;
        esac
    done < <(otool -L "$f" | awk 'NR > 1 { print $1 }')
    # install_name_tool invalidates the ad-hoc signature.
    [ "$changed" -eq 1 ] && codesign --force --sign - "$f" >/dev/null 2>&1
    echo "relocated: $(basename "$f")"
done

# Fail if anything still points into the build tree.
# (otool prints each file's own path as a header line: only check the dependency lines.)
leftover="$(for f in "$LIB_DIR"/*.dylib; do otool -L "$f" | awk 'NR > 1 { print $1 }'; done | grep -F "$OUT_ROOT/" || true)"
if [ -n "$leftover" ]; then
    echo "$leftover" >&2
    echo "error: dylibs still reference $OUT_ROOT" >&2
    exit 1
fi
