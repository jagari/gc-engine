# GC-Engine

Wine 11.0 + [DXMT](https://github.com/3Shain/dxmt) v0.80 for running Windows games on Apple Silicon Macs
(x86_64 under Rosetta 2), built reproducibly from pinned upstream sources and the patches in this repository.
It is the engine used by GameChannel; releases are downloaded and installed by the app.

## What is patched
| Patch | Why |
| --- | --- |
| `wine/0001` winemac: export `macdrv_functions` | DXMT needs them to present into Wine 11 windows |
| `wine/0002` kernelbase: CEF switches for `steamwebhelper.exe` | Steam's UI: `--in-process-gpu` (cross-process presentation is unsupported → black window) and GPU rasterization (Wine reports no GPU ids → Chromium rasterizes on the CPU) |
| `wine/0003` msync | Mach-semaphore NT synchronization (`WINEMSYNC=1`), ported from the CrossOver 26.0.0 sources (msync by Marc-Aurel Zent) |
| `wine/0004` vertical-blank waits | `D3DKMTWaitForVerticalBlankEvent` and dxgi `WaitForVBlank` wait for the display (CADisplayLink; CVDisplayLink is capped at 60 Hz under Rosetta) |
| `dxmt/0001`–`0002` | Build fixes for GCC 16 and the current Metal toolchain |
| `dxmt/0003` | dxgi `WaitForVBlank` waits for the display refresh |

## Build
```sh
brew install cmake ninja meson bison flex mingw-w64 pkgconf xz   # plus Xcode 16+ with the Metal toolchain
./build_gc_engine.sh --check          # toolchain preflight
./build_gc_engine.sh --apply          # fetch → patch → build → stage into out/<component>
./scripts/smoke_test.sh out           # Wine boots; msync synchronization works
```
`manifest.json` pins every source (git tags, or tarballs with SHA-256). Patches in `patches/<component>/` are applied
in lexical order.

## Releases
Tag `vX.Y.Z` → GitHub Actions builds everything on macOS and publishes `gc-engine-wine-<tag>.tar.xz`,
`gc-engine-dxmt-<tag>.tar.xz`, `SHA256SUMS` and `gc-engine.json` (what each archive installs, size, sha256).

## Licenses
Wine and the msync patchset are LGPL-2.1-or-later; DXMT is zlib-licensed; FreeType (FTL), GnuTLS (LGPL-2.1+),
nettle (LGPL-3+/GPL-2+), GMP (LGPL-3+/GPL-2+) and libtasn1 (LGPL-2.1+) are bundled as dynamic libraries.
The corresponding source of every binary in a release is the upstream source pinned in `manifest.json` plus the
patches in this repository at the release tag. The build scripts and patches in this repository are provided under
LGPL-2.1-or-later.
