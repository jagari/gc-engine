#!/bin/bash
# Builds the x86_64 KosmicKrisp Vulkan driver (procrastinine/maclauncher-kosmickrisp, MIT, on Mesa) for x86_64 Wine
# under Rosetta, and stages it as $GC_PREFIX/lib/libvulkan_kosmickrisp.dylib + licenses/.
#
# Called from manifest.json (component "kosmickrisp") with GC_SRC = the fork checkout (sources/mesa submodule at the
# fork's pinned Mesa revision). The fork's own buildKosmic() applies its patches, builds the arm64 Mesa compilers
# (mesa_clc, vtn_bindgen2, kk_clc) and then cross-builds the driver for x86_64.
#
# Host needs (brew): node llvm libclc spirv-llvm-translator spirv-tools glslang zstd meson ninja pkgconf bison python@3.
# The x86_64 target needs SPIRV-Tools, zstd and expat: SPIRV-Tools and zstd are built here as x86_64 static libraries,
# expat comes from the macOS SDK.
set -euo pipefail
: "${GC_SRC:?}" "${GC_BUILD:?}" "${GC_PREFIX:?}"
JOBS="${GC_JOBS:-6}"; [ "$JOBS" -le 6 ] || JOBS=6
SPIRV_REF="vulkan-sdk-1.4.335.0"
ZSTD_URL="https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz"
ZSTD_SHA="eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3"

deps="$GC_BUILD/x86deps"; pc="$deps/lib/pkgconfig"; tools="$GC_BUILD/tools"
mkdir -p "$deps/include" "$pc" "$tools"
SDK="$(xcrun --show-sdk-path)"

# Python with meson + Mesa's generators (mako, yaml, packaging).
# Mesa needs Python >= 3.10: macOS's /usr/bin/python3 is 3.9, so take Homebrew's.
PY="$(brew --prefix)/bin/python3"
"$PY" -c 'import sys; sys.exit(sys.version_info < (3, 10))' || { echo "need Homebrew python3 >= 3.10" >&2; exit 2; }
if [ ! -x "$tools/venv/bin/meson" ] || ! "$tools/venv/bin/python" -c 'import sys; sys.exit(sys.version_info < (3, 10))'; then
    rm -rf "$tools/venv"
    "$PY" -m venv "$tools/venv"
    "$tools/venv/bin/pip" install -q meson mako pyyaml packaging
fi

# x86_64 SPIRV-Tools (static).
if [ ! -f "$pc/SPIRV-Tools.pc" ]; then
    rm -rf "$tools/SPIRV-Headers" "$tools/SPIRV-Tools"
    git clone -q --depth 1 --branch "$SPIRV_REF" https://github.com/KhronosGroup/SPIRV-Headers.git "$tools/SPIRV-Headers"
    git clone -q --depth 1 --branch "$SPIRV_REF" https://github.com/KhronosGroup/SPIRV-Tools.git "$tools/SPIRV-Tools"
    cmake -S "$tools/SPIRV-Tools" -B "$tools/spvt-x86" -G Ninja -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_OSX_ARCHITECTURES=x86_64 -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DCMAKE_INSTALL_PREFIX="$deps" \
        -DSPIRV-Headers_SOURCE_DIR="$tools/SPIRV-Headers" -DSPIRV_SKIP_EXECUTABLES=ON -DSPIRV_SKIP_TESTS=ON \
        -DBUILD_SHARED_LIBS=OFF
    cmake --build "$tools/spvt-x86" -j "$JOBS"
    cmake --install "$tools/spvt-x86"
fi

# x86_64 zstd (static).
if [ ! -f "$pc/libzstd.pc" ]; then
    curl -fsSL --retry 3 -o "$tools/zstd.tar.gz" "$ZSTD_URL"
    [ "$(shasum -a 256 "$tools/zstd.tar.gz" | cut -d' ' -f1)" = "$ZSTD_SHA" ] || { echo "zstd checksum mismatch" >&2; exit 4; }
    rm -rf "$tools/zstd"; mkdir -p "$tools/zstd"; tar -xf "$tools/zstd.tar.gz" -C "$tools/zstd" --strip-components 1
    make -s -C "$tools/zstd/lib" -j "$JOBS" libzstd.a CC="clang -arch x86_64 -mmacosx-version-min=26.0"
    cp "$tools/zstd/lib/libzstd.a" "$deps/lib/"
    cp "$tools/zstd/lib/zstd.h" "$tools/zstd/lib/zdict.h" "$tools/zstd/lib/zstd_errors.h" "$deps/include/"
    printf 'prefix=%s\nName: zstd\nDescription: zstd x86_64 static\nVersion: 1.5.7\nLibs: -L${prefix}/lib -lzstd\nCflags: -I${prefix}/include\n' \
        "$deps" > "$pc/libzstd.pc"
fi

# expat from the SDK (both architectures), for the target and the native compilers.
for dir in "$pc" "$tools/pc-native"; do
    mkdir -p "$dir"
    printf 'prefix=%s/usr\nName: expat\nDescription: expat from the macOS SDK\nVersion: 2.6.0\nLibs: -L${prefix}/lib -lexpat\nCflags: -I${prefix}/include\n' \
        "$SDK" > "$dir/expat.pc"
done

BREW="$(brew --prefix)"
native_pc="$tools/pc-native"
for p in zstd libclc spirv-llvm-translator spirv-tools; do native_pc="$native_pc:$BREW/opt/$p/lib/pkgconfig"; done

cat > "$tools/build.mjs" <<EOF
import {buildKosmic} from '$GC_SRC/kosmickrisp-build.mjs';
const r = buildKosmic({architecture: 'x64', source: '$GC_SRC/sources/mesa', work: '$GC_BUILD/work',
    meson: '$tools/venv/bin/meson', ninja: '$(command -v ninja)', llvm: '$BREW/opt/llvm', jobs: $JOBS,
    pkgConfigPath: '$native_pc', targetPkgConfigPath: '$pc'});
console.log('KOSMIC_LIBRARY=' + r.library);
EOF
library="$(PATH="$tools/venv/bin:$BREW/opt/bison/bin:$PATH" node "$tools/build.mjs" | sed -n 's/^KOSMIC_LIBRARY=//p' | tail -1)"
[ -f "$library" ] || { echo "KosmicKrisp build produced no library" >&2; exit 5; }
lipo -info "$library" | grep -q x86_64 || { echo "KosmicKrisp library is not x86_64" >&2; exit 5; }

rm -rf "$GC_PREFIX"; mkdir -p "$GC_PREFIX/lib" "$GC_PREFIX/licenses/kosmickrisp"
cp "$library" "$GC_PREFIX/lib/"
cp -R "$(dirname "$(dirname "$library")")/licenses/." "$GC_PREFIX/licenses/kosmickrisp/"
cp "$GC_SRC/LICENSE" "$GC_PREFIX/licenses/kosmickrisp/maclauncher-kosmickrisp-LICENSE.txt"
echo "staged $(basename "$library") ($(lipo -archs "$GC_PREFIX/lib/libvulkan_kosmickrisp.dylib"))"
