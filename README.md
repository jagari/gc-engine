# GC-Engine

Wine 11.0 + [DXMT](https://github.com/3Shain/dxmt) v0.80, with FFmpeg and GStreamer for video, for running Windows games on Apple Silicon Macs
(x86_64 under Rosetta 2), built reproducibly from pinned upstream sources and the patches in this repository.
It is the engine used by GameChannel; releases are downloaded and installed by the app.

## What is patched
| Patch | Why |
| --- | --- |
| `wine/0001` winemac: export `macdrv_functions` | DXMT needs them to present into Wine 11 windows |
| `wine/0002` kernelbase: CEF switches for `steamwebhelper.exe` | Steam's UI: `--in-process-gpu` (cross-process presentation is unsupported → black window) and GPU rasterization (Wine reports no GPU ids → Chromium rasterizes on the CPU) |
| `wine/0003` msync | Mach-semaphore NT synchronization (`WINEMSYNC=1`), ported from the CrossOver 26.0.0 sources (msync by Marc-Aurel Zent) |
| `wine/0004` vertical-blank waits | `D3DKMTWaitForVerticalBlankEvent` and dxgi `WaitForVBlank` wait for the display (CADisplayLink; CVDisplayLink is capped at 60 Hz under Rosetta) |
| `wine/0005` winemac: `WINEMAC_NO_SYSTRAY` | The background Steam client gets no menu-bar status item (tray icon calls still succeed) |
| `wine/0006` wow64cpu: Rosetta 2 far-call workaround | Rosetta 2 can keep running the 64-bit thunks in 32-bit mode, which crashes or hangs 32-bit Mono/Unity games (Wine bug 58197). From CrossOver 26.3.0 |
| `wine/0007` winemac: D3DMetal hooks | The full `macdrv_functions` table, `WineMetalLayer` and client surfaces that Apple's D3DMetal (Game Porting Toolkit) calls; replaces the reduced table of 0001 (DXMT uses the same table). Ported from CrossOver 26.0.0 (CodeWeavers) |
| `wine/0008` ntdll: D3DMetal support | ms_abi entry points for `libd3dshared.dylib`, its non-native code regions (`CX_APPLEGPTK_LIBD3DSHARED_PATH`), the `__wine_unix_call` export, and CrossOver's macOS `%gs` layout (pthread TSD with mirrored TEB fields), which D3DMetal's DLLs rely on. Ported from CrossOver 26.0.0 |
| `wine/0009` mfreadwrite: shared output textures | The source reader's D3D11 frames are created shareable (`D3D11_RESOURCE_MISC_SHARED`) and honour `MF_SOURCE_READER_D3D11_BIND_FLAGS`, so Unity's VideoPlayer can open them on its own device (`IDXGIResource::GetSharedHandle`); without it intro videos stop after the first frames |
| `wine/0010` win32u: `EnableMouseInPointer` | Unity 6 games (R.E.P.O.) read mouse buttons only from `WM_POINTER` messages; without it clicks never arrive. Backport of upstream 71b686ce9f (wine-11.3) |
| `wine/0011` winemac: `NSTextInput` | With `NSTextInputClient` the macOS Korean input method commits the first key after a 한/영 switch instead of composing it. Backport of upstream 6725f8d94f (wine-11.21) |
| `wine/0012` ntdll: last error at `%gs:0x68` | On macOS `%gs` is not the TEB, and Mono's JIT reads the last error from `%gs:0x68`: Unity games saw a wrong error code (`File.Delete` of a missing file throws, `File.Exists` can be wrong; Core Keeper could not store Steam Cloud saves). SetLastError mirrors it there; `gmtime()`, which uses that slot, goes to `gmtime_r()` |
| `wine/0013` ntdll: harden `%gs:0x68` & hooks | Unix `RtlSetLastWin32Error` and `init_syscall_frame` zero-extend all 8 bytes at `%gs:0x68` (`movq`), and `localtime()`/`gmtime()` hooks install before `apple_main_thread()` spawns the Wine thread |
| `dxmt/0001`–`0002` | Build fixes for GCC 16 and the current Metal toolchain |
| `dxmt/0003` | dxgi `WaitForVBlank` waits for the display refresh |

## Build
```sh
brew install cmake ninja meson bison flex mingw-w64 pkgconf xz   # plus Xcode 16+ with the Metal toolchain
./build_gc_engine.sh --check          # toolchain preflight
./build_gc_engine.sh --apply          # fetch → patch → build → stage into out/<component>
./scripts/smoke_test.sh out           # Wine boots; msync synchronization works; an H.264/AAC MP4 decodes
```
`manifest.json` pins every source (git tags, or tarballs with SHA-256). Patches in `patches/<component>/` are applied
in lexical order. With `GC_CCACHE=ccache` set, Wine compiles through ccache.

## Releases
Tag `vX.Y.Z` → GitHub Actions builds everything on macOS and publishes `gc-engine-wine-<tag>.tar.xz`,
`gc-engine-dxmt-<tag>.tar.xz`, `SHA256SUMS` and `gc-engine.json` (what each archive installs, size, sha256).
Pushes to main that change a build input run the same build without releasing, to refresh the caches a tag build
reads: unchanged components (including LLVM) are restored instead of rebuilt (`scripts/ci_cache.py`), caches are saved
only from main, and Wine recompiles only changed files through ccache (saved only when there are cache misses, checked
against the real compiler/SDK versions). Push main before the tag, and let that run finish, for the fastest release.

## Video (Media Foundation)
Wine 11 plays video with two host libraries, both built here for x86_64 and bundled in the Wine archive:
- **FFmpeg 7.1.1** (`winedmo`): demuxers, parsers and bitstream filters only. No decoders or encoders, nothing GPL or
  nonfree.
- **GStreamer 1.26.11** (`winegstreamer`): decodebin, parsers and conversion, with decoding by macOS itself:
  `vtdec` (VideoToolbox: H.264, HEVC) and `atdec` (AudioToolbox: AAC, MP3). Plugins go in `lib/gstreamer-1.0`;
  GameChannel sets `GST_PLUGIN_SYSTEM_PATH_1_0` to it and keeps the plugin registry in the bottle.

`scripts/bundle_media.sh` copies the libraries these need into `lib/` and makes them relocatable.

## D3DMetal
GC-Engine does not include D3DMetal. It is part of Apple's Game Porting Toolkit and comes under Apple's license; the
patches above only let Wine 11 load it. GameChannel points Wine at an installed copy through
`CX_APPLEGPTK_LIBD3DSHARED_PATH=<GPTK>/lib/external/libd3dshared.dylib`.

## Licenses
Wine, the msync patchset and the D3DMetal support ported from CrossOver (wine/0007, wine/0008; Copyright CodeWeavers, Inc.) are LGPL-2.1-or-later; DXMT is zlib-licensed; FreeType (FTL), GnuTLS (LGPL-2.1+),
nettle (LGPL-3+/GPL-2+), GMP (LGPL-3+/GPL-2+), libtasn1 (LGPL-2.1+), FFmpeg (LGPL-2.1+; built without GPL or nonfree
parts), GStreamer (LGPL-2.1+), GLib (LGPL-2.1+, with PCRE2 (BSD-3-Clause) linked in), proxy-libintl (LGPL-2.1+) and
libffi (MIT) are bundled as dynamic libraries. GLib, PCRE2, proxy-libintl and libffi are the versions GStreamer
1.26.11 pins in its meson subprojects. `tests/media/test.mp4` is a generated test pattern and tone.
The corresponding source of every binary in a release is the upstream source pinned in `manifest.json` plus the
patches in this repository at the release tag. The build scripts and patches in this repository are provided under
LGPL-2.1-or-later.
