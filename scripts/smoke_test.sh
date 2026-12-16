#!/usr/bin/env bash
# Smoke test for a staged GC-Engine (out/): Wine boots a prefix, NT sync objects work with msync and
# Media Foundation decodes an H.264/AAC MP4.
set -euo pipefail
OUT="${1:?usage: smoke_test.sh <out dir>}"
WINE="$OUT/wine/bin/wine"
TMP="$(mktemp -d)"
trap 'WINEPREFIX="$TMP/prefix" "$OUT/wine/bin/wineserver" -k 2>/dev/null || true; rm -rf "$TMP"' EXIT
cat > "$TMP/sync.c" <<'C'
#include <windows.h>
#include <stdio.h>
static HANDLE ping, pong, mtx; static volatile LONG counter;
static DWORD WINAPI ponger(void *p) { for (int i = 0; i < 20000; i++) { WaitForSingleObject(ping, INFINITE); SetEvent(pong); } return 0; }
static DWORD WINAPI worker(void *p) { for (int i = 0; i < 5000; i++) { WaitForSingleObject(mtx, INFINITE); counter++; ReleaseMutex(mtx); } return 0; }
int main(void) {
    ping = CreateEventA(0, FALSE, FALSE, 0); pong = CreateEventA(0, FALSE, FALSE, 0); mtx = CreateMutexA(0, FALSE, 0);
    HANDLE t = CreateThread(0, 0, ponger, 0, 0, 0);
    for (int i = 0; i < 20000; i++) { SetEvent(ping); WaitForSingleObject(pong, INFINITE); }
    WaitForSingleObject(t, INFINITE);
    HANDLE w[4]; for (int i = 0; i < 4; i++) w[i] = CreateThread(0, 0, worker, 0, 0, 0);
    WaitForMultipleObjects(4, w, TRUE, INFINITE);
    printf("SYNC %s\n", counter == 20000 ? "OK" : "FAIL"); return counter == 20000 ? 0 : 1;
}
C
x86_64-w64-mingw32-gcc -O2 -o "$TMP/sync.exe" "$TMP/sync.c"
export WINEPREFIX="$TMP/prefix" WINEDEBUG=-all WINEDLLOVERRIDES="mscoree,mshtml=" DYLD_FALLBACK_LIBRARY_PATH="$OUT/wine/lib"
"$WINE" --version
"$WINE" wineboot -i >/dev/null 2>&1
"$OUT/wine/bin/wineserver" -w
WINEMSYNC=1 "$WINE" "$TMP/sync.exe" | tr -d '\r' | tee "$TMP/result.txt"
grep -q "SYNC OK" "$TMP/result.txt"

# Media Foundation video: FFmpeg demuxing (winedmo) and GStreamer decoding (winegstreamer, Apple decoders),
# with the environment GameChannel sets (EngineManager.mediaEnvironment).
HERE="$(cd "$(dirname "$0")/.." && pwd)"
x86_64-w64-mingw32-gcc -municode -O1 -o "$TMP/media.exe" "$HERE/tests/media/media.c" -lmfplat -lmfreadwrite -lmfuuid -lole32 -luuid
cp "$HERE/tests/media/test.mp4" "$TMP/prefix/drive_c/test.mp4"
GST_PLUGIN_SYSTEM_PATH_1_0="$OUT/wine/lib/gstreamer-1.0" GST_PLUGIN_PATH_1_0="" GST_REGISTRY_1_0="$TMP/registry.bin" \
    GST_REGISTRY_FORK=no WINEMSYNC=1 "$WINE" "$TMP/media.exe" 'C:\test.mp4' | tr -d '\r' | tee "$TMP/media.txt"
grep -q "MEDIA OK" "$TMP/media.txt"
test -f "$OUT/dxmt/x86_64-windows/d3d11.dll" && test -f "$OUT/dxmt/x86_64-unix/winemetal.so"
echo "smoke test passed"
