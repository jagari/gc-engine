#!/usr/bin/env bash
# Bundle FFmpeg and GStreamer into a staged Wine, so Media Foundation video works without Homebrew:
#   <wine>/lib/                 libav*, libgst*, GLib and their dependencies
#   <wine>/lib/gstreamer-1.0/   the GStreamer plugins (GameChannel sets GST_PLUGIN_SYSTEM_PATH_1_0 here)
# winedmo.so and winegstreamer.so link these libraries directly. Every install name that points into the
# build tree becomes @rpath/<name>, and each Mach-O gets an rpath to <wine>/lib.
#   bundle_media.sh <wine prefix> <build output root>
set -euo pipefail
WINE="$1"
OUT_ROOT="$2"
LIB="$WINE/lib"
PLUGINS="$LIB/gstreamer-1.0"
UNIX="$LIB/wine/x86_64-unix"
SEARCH="$OUT_ROOT/ffmpeg/lib $OUT_ROOT/gstreamer/lib"

for f in winedmo.so winegstreamer.so; do
    [ -f "$UNIX/$f" ] || { echo "error: $UNIX/$f was not built (FFmpeg/GStreamer not found by configure?)" >&2; exit 1; }
done

rm -rf "$PLUGINS"
mkdir -p "$PLUGINS"
cp "$OUT_ROOT"/gstreamer/lib/gstreamer-1.0/*.dylib "$PLUGINS/"
# Without these the decoders would be missing at run time and every video would fail.
for p in applemedia osxaudio isomp4 playback typefindfunctions videoparsersbad audioparsers videoconvertscale \
         audioconvert audioresample coreelements app deinterlace videofilter; do
    [ -f "$PLUGINS/libgst$p.dylib" ] || { echo "error: GStreamer plugin $p is missing" >&2; exit 1; }
done

# Path of a dependency inside the build tree, or nothing if it lies outside it (system libraries).
build_path() {
    local dep="$1" dir
    case "$dep" in
        "$OUT_ROOT"/*) echo "$dep"; return ;;
        @rpath/*)
            for dir in $SEARCH; do
                [ -e "$dir/${dep#@rpath/}" ] && { echo "$dir/${dep#@rpath/}"; return 0; }
            done ;;
    esac
    return 0
}

# Dependencies of a Mach-O, without its own install name (which otool -L lists first for a dylib).
deps() {
    local id
    id="$(otool -D "$1" | sed -n 2p)"
    otool -L "$1" | awk -v id="$id" 'NR > 1 && $1 != id { print $1 }'
}

# Copy the libraries the Wine modules and plugins need, transitively, under their install-name leaf.
copied=""
queue="$UNIX/winedmo.so $UNIX/winegstreamer.so $(ls "$PLUGINS"/*.dylib | tr '\n' ' ')"
while [ -n "$queue" ]; do
    next=""
    for f in $queue; do
        while read -r dep; do
            src="$(build_path "$dep")"
            [ -n "$src" ] || continue
            leaf="$(basename "$dep")"
            [ -e "$LIB/$leaf" ] && continue
            cp -L "$src" "$LIB/$leaf"
            chmod u+w "$LIB/$leaf"
            next="$next $LIB/$leaf"
            copied="$copied $LIB/$leaf"
        done < <(deps "$f")
    done
    queue="$next"
done

relocate() {
    local f="$1" rpath="$2" id dep r
    id="$(otool -D "$f" | sed -n 2p)"
    case "$id" in "$OUT_ROOT"/*|@rpath/*) install_name_tool -id "@rpath/$(basename "$id")" "$f" 2>/dev/null ;; esac
    while read -r dep; do
        case "$dep" in "$OUT_ROOT"/*) install_name_tool -change "$dep" "@rpath/$(basename "$dep")" "$f" 2>/dev/null ;; esac
    done < <(deps "$f")
    while read -r r; do
        case "$r" in "$OUT_ROOT"*|/private/*|/Users/*|/tmp/*) install_name_tool -delete_rpath "$r" "$f" 2>/dev/null ;; esac
    done < <(otool -l "$f" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }')
    otool -l "$f" | awk '/cmd LC_RPATH/ { getline; getline; print $2 }' | grep -qx "$rpath" \
        || install_name_tool -add_rpath "$rpath" "$f" 2>/dev/null
    # install_name_tool invalidates the ad-hoc signature.
    codesign --force --sign - "$f" >/dev/null 2>&1
}

for f in "$UNIX/winedmo.so" "$UNIX/winegstreamer.so"; do relocate "$f" @loader_path/../..; done
for f in "$PLUGINS"/*.dylib; do relocate "$f" @loader_path/..; done
for f in $copied; do relocate "$f" @loader_path; done

# Fail if anything still points into the build tree, or names an @rpath library that is not bundled.
status=0
for f in "$UNIX/winedmo.so" "$UNIX/winegstreamer.so" "$PLUGINS"/*.dylib "$LIB"/*.dylib; do
    while read -r dep; do
        case "$dep" in
            "$OUT_ROOT"/*) echo "error: $(basename "$f") still references $dep" >&2; status=1 ;;
            @rpath/*) [ -e "$LIB/${dep#@rpath/}" ] || [ -e "$UNIX/${dep#@rpath/}" ] || { echo "error: $(basename "$f") needs ${dep#@rpath/}, not bundled" >&2; status=1; } ;;
        esac
    done < <(deps "$f")
done
[ "$status" -eq 0 ] || exit 1
echo "bundled media: $(ls "$PLUGINS" | wc -l | tr -d ' ') GStreamer plugins, $(du -sh "$LIB" | cut -f1) in lib/"
