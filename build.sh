#!/bin/bash
# Build the open-source parts of the native ARM64 Beat Saber runtime.
#
# Output (out/):
#   lsteamclient_a64.dll  Proton lsteamclient, Windows half, pure aarch64 (Wine builtin)
#   wineopenxr_a64.dll    Proton wineopenxr, Windows half, pure aarch64 (Wine builtin)
#   steam_api64.dll       Steamworks SDK 1.61 flat API on top of lsteamclient_a64
#   openxr_loader.dll     Khronos OpenXR loader 1.1.45 for Windows ARM64 (patched)
#   dxgi.dll, d3d11.dll   DXVK (Proton's commit) for aarch64
#   MonoPosixHelper.dll   Mono's zlib helper (System.IO.Compression) for Windows ARM64
#   winhttp.dll           BSIPA's Doorstop injector (mod loader entry point) for Windows ARM64
#   MonoMod.Core.dll      unmodified upstream 1.3.4 (Windows ARM64 ABI, Harmony)
#   LIV_Bridge.dll        stub for the LIV SDK's x64-only native bridge (reports: no LIV capture)
#   ucrtbs64.dll, vcruntime140.dll, msvcp140.dll  private Wine C++ runtime with the upstream EH fix
#
# Runs inside Valve's Proton SDK image pinned in versions.env (PROTONSDK_IMAGE) and uses its
# llvm-mingw; ./sdk-build.sh [step...] starts it there.
#
# Usage: ./build.sh [step...]   steps: fetch wine-tools lsteamclient wineopenxr
#                                      steam-api openxr-loader dxvk monoposixhelper doorstop monomod
#                                      liv-bridge wine-runtime
#        (default, or `all`: every step, in that order; `all package` builds and packages in one run)
#        ./build.sh package        release tarball of out/ + installer + licenses into dist/
#                                  (version: $BS_ARM64_VERSION, else `git describe --tags`)
#        BS_ARM64_PROTON=<tag> ./build.sh [step...]
#                                  build against another Proton version: the pins in proton/<tag>.env
#                                  replace versions.env's; own trees and output (deps/<tag>, obj-<tag>,
#                                  out-<tag>). dist/bs-arm64-manifest.json lists every pin set's tarball.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")" && pwd)
source "$ROOT/versions.env"
DEPS=$ROOT/deps
SRC=$DEPS          # Proton, Wine and DXVK trees of this build's pins
OUT=$ROOT/out
OBJ=$ROOT/obj
PINS_OVERRIDE=
if [ -n "${BS_ARM64_PROTON:-}" ] && [ "$BS_ARM64_PROTON" != "$PROTON_TAG" ]; then
    PINS_OVERRIDE=$ROOT/proton/$BS_ARM64_PROTON.env
    [ -f "$PINS_OVERRIDE" ] || { echo "no pins for $BS_ARM64_PROTON: $PINS_OVERRIDE missing" >&2; exit 1; }
    for key in PROTONSDK_IMAGE PROTON_COMMIT WINE_COMMIT DXVK_COMMIT; do
        grep -q "^$key=" "$PINS_OVERRIDE" ||
            { echo "$PINS_OVERRIDE must set $key (its own Proton version's)" >&2; exit 1; }
    done
    source "$PINS_OVERRIDE"
    [ "$PROTON_TAG" = "$BS_ARM64_PROTON" ] || { echo "$PINS_OVERRIDE must set PROTON_TAG=$BS_ARM64_PROTON" >&2; exit 1; }
    SRC=$DEPS/$PROTON_TAG
    OUT=$ROOT/out-$PROTON_TAG
    OBJ=$ROOT/obj-$PROTON_TAG
fi
# Only the pinned SDK image's llvm-mingw may produce release DLLs, so the output never depends on
# a host toolchain. sdk-build.sh passes the image it started; it must be this pin set's image.
TC=/opt/llvm-mingw
if [ "${BS_ARM64_SDK_IMAGE:-}" != "$PROTONSDK_IMAGE" ] || [ ! -x "$TC/bin/aarch64-w64-mingw32-clang" ]; then
    echo "build.sh runs inside $PROTONSDK_IMAGE; start it with ./sdk-build.sh" >&2
    exit 1
fi
JOBS=$(nproc)
# Reproducible output, so two builds of the same pins can be compared byte for byte. lld writes the
# link time into PE files (COFF header, debug directory); we ask it for 0 with an explicit flag
# rather than depend on how each linker version treats SOURCE_DATE_EPOCH. The MinGW driver spells
# that --no-insert-timestamp; it covers our own links, CMake and Meson. check_dlls.py (package
# step) proves no link missed it.
REPRO_LDFLAGS=(-Wl,--no-insert-timestamp)
# Wine links in MSVC style (lld-link), which only understands its own spelling of the same request.
WINE_REPRO_LDFLAGS=(-Wl,-timestamp:0)
# SOURCE_DATE_EPOCH (this repository's commit time) is exported for tools that embed a date. lld
# honours it too, but the explicit zero-timestamp flags above take precedence for every link.
SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git -C "$ROOT" log -1 --format=%ct)} ||
    { echo "can't read this repository's commit time; set SOURCE_DATE_EPOCH" >&2; exit 1; }
[[ $SOURCE_DATE_EPOCH =~ ^[1-9][0-9]{0,9}$ ]] ||
    { echo "SOURCE_DATE_EPOCH must be seconds since 1970 (got '$SOURCE_DATE_EPOCH')" >&2; exit 1; }
export SOURCE_DATE_EPOCH
CC=$TC/bin/aarch64-w64-mingw32-clang
CXX=$TC/bin/aarch64-w64-mingw32-clang++
DLLTOOL=$TC/bin/aarch64-w64-mingw32-dlltool
PROTON=$SRC/proton
WINE=$SRC/wine
WINE_TOOLS=$SRC/wine-tools
DXVK=$SRC/dxvk

# Build output from another image (or from the llvm-mingw older build.sh versions downloaded into
# deps/) is discarded: meson, CMake and Wine's tools would otherwise keep using the compilers and
# host binaries they were set up with.
# The same when WINE_COMMIT changes (Wine's tools and headers come from it) and when the link flags
# change: a configured Meson build directory keeps the flags it was set up with, and rebuilding
# everything is simpler than tracking which build directories would.
BUILD_STAMP=$OBJ/.bs-arm64-build-inputs
build_inputs="$PROTONSDK_IMAGE $WINE_COMMIT ${REPRO_LDFLAGS[*]} ${WINE_REPRO_LDFLAGS[*]}"
if [ "$(cat "$BUILD_STAMP" 2>/dev/null || true)" != "$build_inputs" ]; then
    rm -rf "${OBJ:?}" "${OUT:?}" "${WINE_TOOLS:?}" "${DEPS:?}/llvm-mingw"
fi
mkdir -p "$DEPS" "$SRC" "$OUT" "$OBJ"
echo "$build_inputs" > "$BUILD_STAMP"
# How to refetch this pin set's sources, for error messages.
FETCH_HINT="${PINS_OVERRIDE:+BS_ARM64_PROTON=$PROTON_TAG }./sdk-build.sh fetch"

log() { printf '\n==> %s\n' "$*"; }

# Mark a PE file as a Wine builtin so Wine resolves it through WINEDLLPATH and loads
# its unix half (<name>.so) from there.
mark_wine_builtin() {
    python3 - "$1" <<'PY'
import struct, sys
d = bytearray(open(sys.argv[1], 'rb').read())
assert struct.unpack_from('<I', d, 0x3c)[0] >= 0x60, 'DOS stub too small for the builtin marker'
d[0x40:0x60] = b'Wine builtin DLL'.ljust(32, b'\0')
open(sys.argv[1], 'wb').write(d)
PY
}

# Stop unless <dir> is the top of its own git repository. A missing or broken .git would otherwise
# make git use the enclosing bs-arm64 repository, and resetting that would discard local work.
require_own_checkout() { # <dir>
    local top
    top=$(git -C "$1" rev-parse --show-toplevel 2>/dev/null) || top=
    if [ -z "$top" ] || ! [ "$top" -ef "$1" ]; then
        echo "$1 is not its own git checkout; delete it and run $FETCH_HINT" >&2
        exit 1
    fi
}

# Network commands get a few attempts: one dropped connection to GitHub has failed a whole CI build
# before. A failed clone, fetch or ls-remote leaves nothing a second attempt would trip over, and
# submodule update keeps what it already cloned. Wrap only plain commands, not shell functions:
# set -e is suspended inside the && below, so a function's failing steps would go unnoticed. A
# permanent error (a wrong pin) fails too, just after the waits.
retry() { # <command...>
    local attempt
    for attempt in 1 2 3; do
        "$@" && return 0
        if [ "$attempt" = 3 ]; then
            echo "giving up after 3 attempts: $(printf '%q ' "$@")" >&2
            return 1
        fi
        echo "attempt $attempt of 3 failed: $(printf '%q ' "$@"); retrying in $((attempt * 30)) s" >&2
        sleep $((attempt * 30))
    done
}
# A transfer that stalls never times out by itself; abort it so retry gets a failure to act on.
export GIT_HTTP_LOW_SPEED_LIMIT=1024 GIT_HTTP_LOW_SPEED_TIME=120

# Reset a git checkout (and its submodules) to a pinned commit, discarding earlier patches and any
# other local change, so the patches always go onto clean, pinned sources.
reset_checkout() { # <git checkout> <commit>
    require_own_checkout "$1"
    if ! git -C "$1" cat-file -e "$2^{commit}" 2>/dev/null; then
        echo "$2 is not in $1; delete that directory and run $FETCH_HINT" >&2
        exit 1
    fi
    git -C "$1" checkout -q -f "$2"
    git -C "$1" clean -q -fd
    if [ -f "$1/.gitmodules" ]; then
        retry git -C "$1" submodule update -q --init --recursive --force
        git -C "$1" submodule foreach -q --recursive git clean -q -fd
    fi
}

# Patch list entries: an absolute "<patch>" path (applied in the checkout), or "<subdir>:<patch>"
# with a relative subdir (applied in that submodule).
patch_file() { case $1 in /*) echo "$1" ;; *) echo "${1#*:}" ;; esac; }

# Fingerprint of a patched checkout: the pinned commit, the patch list and contents, and the
# tree's actual state (diff and untracked files, submodules included). Equal to the stored one only
# if the tree is exactly what reset + patching produced, so an unchanged tree isn't reset and
# rebuilt.
checkout_state() { # <git checkout> <commit> <patch entry>...
    local dir=$1 commit=$2 entry
    shift 2
    { echo "$commit"; git -C "$dir" rev-parse HEAD; printf '%s\n' "$@"
      for entry in "$@"; do sha256sum "$(patch_file "$entry")"; done
      git -C "$dir" diff HEAD --submodule=diff
      git -C "$dir" status --porcelain --ignore-submodules=none
      git -C "$dir" submodule foreach -q --recursive 'echo "$displaypath"; git status --porcelain'
    } | sha256sum | cut -d' ' -f1
}

# Reset a checkout to <commit> and apply the patches, unless it is already in that state.
patch_checkout() { # <git checkout> <commit> <patch entry>...
    local dir=$1 commit=$2 stamp entry
    shift 2
    require_own_checkout "$dir"
    stamp=$(git -C "$dir" rev-parse --absolute-git-dir)/bs-arm64-patched
    if [ -f "$stamp" ] && [ "$(cat "$stamp")" = "$(checkout_state "$dir" "$commit" "$@")" ]; then
        echo "patched sources up to date: ${dir#"$ROOT"/}"
        return 0
    fi
    reset_checkout "$dir" "$commit"
    for entry in "$@"; do
        case $entry in
            /*) apply_patch "$dir" "$entry" ;;
            *) apply_patch "$dir/${entry%%:*}" "$(patch_file "$entry")" ;;
        esac
    done
    checkout_state "$dir" "$commit" "$@" > "$stamp"
}

# A patch that no longer applies means the pinned source moved; building without it would ship an
# unpatched DLL, so the build stops instead.
apply_patch() { # <git checkout> <patch>
    local dir=$1 patch=$2
    require_own_checkout "$dir"
    if ! git -C "$dir" apply --check "$patch" 2>/dev/null; then
        echo "patch does not apply: ${patch#"$ROOT"/} (in $dir)" >&2
        git -C "$dir" apply --check "$patch" || true
        exit 1
    fi
    git -C "$dir" apply "$patch"
}

git_fetch_commit() { # <url> <commit|tag> <dir>
    local url=$1 rev=$2 dir=$3
    [ -d "$dir/.git" ] && return 0
    git init -q "$dir"
    git -C "$dir" remote add origin "$url"
    retry git -C "$dir" fetch -q --depth 1 origin "$rev"
    git -C "$dir" checkout -q FETCH_HEAD
}

# Stop unless a checkout is at the pinned commit (an older fetch of another pin stays on disk).
require_head() { # <git checkout> <commit>
    require_own_checkout "$1"
    local head
    head=$(git -C "$1" rev-parse -q --verify HEAD) || head="no commit (interrupted fetch?)"
    [ "$head" = "$2" ] || { echo "$1 is at $head, not the pinned $2; delete it and run $FETCH_HINT" >&2; exit 1; }
}

# A commit fetched by id through a GitHub URL can also come from any fork of that repository, so
# Proton, OpenXR-SDK and BSIPA must be their upstream's own release-tag commits (checked before
# they are fetched); Wine and DXVK must be gitlinks of the checked Proton commit, and the Unity
# Mono files are pinned by SHA-256. The tag check needs the network; a commit can't change, so
# once it has passed for a repository, tag and commit (stamp in deps/), it isn't repeated, which
# keeps builds from a complete deps/ offline.
check_tag() { # <name> <repository URL> <tag> <commit>
    local stamp=$DEPS/.bs-arm64-tag-$1 tagged
    [ "$(cat "$stamp" 2>/dev/null || true)" = "$2 $3 $4" ] && return 0
    tagged=$(retry git ls-remote "$2" "refs/tags/$3" "refs/tags/$3^{}" |
             awk -v t="refs/tags/$3" '$2 == t "^{}" { peeled = $1 } $2 == t { plain = $1 }
                                      END { print (peeled != "" ? peeled : plain) }') ||
        { echo "can't list the tags of $2" >&2; exit 1; }
    [ "$tagged" = "$4" ] ||
        { echo "$2: tag $3 is ${tagged:-missing}, not the pinned commit $4" >&2; exit 1; }
    echo "$2 $3 $4" > "$stamp"
}

# WINE_COMMIT and DXVK_COMMIT are fetched by id, which GitHub also serves from forks; requiring
# them to be gitlinks of Valve's tagged Proton commit is what vouches for them.
check_proton_submodules() {
    local wine dxvk
    wine=$(git -C "$PROTON" rev-parse "$PROTON_COMMIT:wine")
    dxvk=$(git -C "$PROTON" rev-parse "$PROTON_COMMIT:dxvk")
    [ "$wine" = "$WINE_COMMIT" ] ||
        { echo "WINE_COMMIT $WINE_COMMIT is not $PROTON_TAG's wine submodule ($wine)" >&2; exit 1; }
    [ "$dxvk" = "$DXVK_COMMIT" ] ||
        { echo "DXVK_COMMIT $DXVK_COMMIT is not $PROTON_TAG's dxvk submodule ($dxvk)" >&2; exit 1; }
}

# Used on every run, also for files kept from an earlier one, so a download that changed on disk
# afterwards stops the build too.
require_sha256() { # <file> <sha256>
    printf '%s  %s\n' "$2" "$1" | sha256sum -c --status - ||
        { echo "$1 does not match its pinned SHA-256 $2; delete it and run $FETCH_HINT" >&2; exit 1; }
}

# Download a file pinned by SHA-256 (HTTPS only, redirects included). It is checked before it is
# kept, and the kept copy again on every run.
fetch_file() { # <url> <dest> <sha256>
    local url=$1 dest=$2 sha=$3
    if [ ! -f "$dest" ]; then
        # curl's own retries, unlike retry(), skip permanent errors (a 404 from a wrong URL fails at
        # once); the speed limit turns a stalled transfer into a retryable timeout.
        curl -fsSL --proto '=https' --proto-redir '=https' --remove-on-error --connect-timeout 60 \
            --retry 2 --retry-delay 30 --retry-connrefused --speed-limit 1024 --speed-time 60 \
            -o "$dest.tmp" "$url"
        if ! printf '%s  %s\n' "$sha" "$dest.tmp" | sha256sum -c --status -; then
            echo "$url is $(sha256sum "$dest.tmp" | cut -d' ' -f1), not its pinned SHA-256 $sha" >&2
            rm -f "$dest.tmp"
            exit 1
        fi
        mv "$dest.tmp" "$dest"
    fi
    require_sha256 "$dest" "$sha"
}

step_fetch() {
    log "sources"
    local proton=https://github.com/ValveSoftware/Proton.git
    check_tag "proton-$PROTON_TAG" "$proton" "$PROTON_TAG" "$PROTON_COMMIT"
    git_fetch_commit "$proton" "$PROTON_COMMIT" "$PROTON"
    require_head "$PROTON" "$PROTON_COMMIT"
    check_proton_submodules
    git_fetch_commit https://github.com/ValveSoftware/wine.git "$WINE_COMMIT" "$WINE"
    require_head "$WINE" "$WINE_COMMIT"
    if [ ! -d "$DXVK/.git" ]; then
        retry git clone -q https://github.com/ValveSoftware/dxvk.git "$DXVK"
        git -C "$DXVK" checkout -q "$DXVK_COMMIT"
        retry git -C "$DXVK" submodule update -q --init --recursive
    fi
    require_head "$DXVK" "$DXVK_COMMIT"
    local openxr=https://github.com/KhronosGroup/OpenXR-SDK.git
    check_tag openxr-sdk "$openxr" "$OPENXR_SDK_TAG" "$OPENXR_SDK_COMMIT"
    git_fetch_commit "$openxr" "$OPENXR_SDK_COMMIT" "$DEPS/OpenXR-SDK"
    require_head "$DEPS/OpenXR-SDK" "$OPENXR_SDK_COMMIT"
    local bsipa=https://github.com/nike4613/BeatSaber-IPA-Reloaded.git
    check_tag bsipa "$bsipa" "$BSIPA_TAG" "$BSIPA_COMMIT"
    git_fetch_commit "$bsipa" "$BSIPA_COMMIT" "$DEPS/bsipa"
    require_head "$DEPS/bsipa" "$BSIPA_COMMIT"
    local mono=https://raw.githubusercontent.com/Unity-Technologies/mono/$UNITY_MONO_COMMIT
    fetch_file "$mono/support/zlib-helper.c" "$DEPS/zlib-helper.c" "$UNITY_MONO_ZLIB_HELPER_SHA256"
    fetch_file "$mono/LICENSE" "$DEPS/mono-LICENSE" "$UNITY_MONO_LICENSE_SHA256"
}

# widl/winebuild plus the IDL-generated and Vulkan headers that Wine-style PE
# modules (lsteamclient, wineopenxr) need. Only tools and headers are built.
step_wine_tools() {
    [ -x "$WINE_TOOLS/tools/winebuild/winebuild" ] && [ -f "$WINE_TOOLS/include/d3d11.h" ] && return 0
    log "wine tools and headers"
    (cd "$WINE" && [ -f configure ] || autoreconf -f)
    (cd "$WINE" && tools/make_specfiles >/dev/null && { tools/make_makefiles >/dev/null 2>&1 || true; })
    (cd "$WINE/dlls/winevulkan" && python3 make_vulkan -x vk.xml -X video.xml)
    mkdir -p "$WINE_TOOLS"
    (cd "$WINE_TOOLS" && PATH=$TC/bin:$PATH "$WINE/configure" -q --without-x --without-freetype \
        --disable-tests --without-gstreamer --without-vulkan --without-wayland --without-alsa \
        --without-pulse --without-dbus --without-gnutls --without-cups --without-sane --without-usb \
        --without-v4l2 --without-krb5 --without-netapi --without-opencl --without-pcap --without-sdl \
        --without-udev --without-unwind --without-gphoto --without-fontconfig >/dev/null)
    local headers
    headers=$(grep -o '^include/[A-Za-z0-9_.]*\.h:' "$WINE_TOOLS/Makefile" | tr -d : | sort -u | grep -v config.h)
    PATH=$TC/bin:$PATH make -C "$WINE_TOOLS" -j"$JOBS" tools/widl/widl tools/winebuild/winebuild >/dev/null
    # shellcheck disable=SC2086
    PATH=$TC/bin:$PATH make -C "$WINE_TOOLS" -k -j"$JOBS" $headers >/dev/null 2>&1 || true
    [ -f "$WINE_TOOLS/include/d3d11.h" ] || { echo "header generation failed" >&2; exit 1; }
}

# Build only the private ARM64 CRT DLLs in an isolated copy of Proton's Wine source.
# The patches name/link the private UCRT and produce ordinary application-local PE files;
# neither the cached Wine checkout nor Proton's shared runtime is modified.
step_wine_runtime() {
    log "private Wine ARM64 C++ runtime"
    local src=$OBJ/wine-runtime-src b=$OBJ/wine-runtime fingerprint
    fingerprint=$( { printf '%s\n' "$WINE_COMMIT" "$PROTONSDK_IMAGE";
                     sha256sum "$ROOT/build.sh" "$ROOT/patches/wine/"*.patch; } | sha256sum | cut -d' ' -f1)
    if [ "$(cat "$src/.bs-arm64-inputs" 2>/dev/null || true)" != "$fingerprint" ]; then
        rm -rf "${src:?}" "${b:?}"
        mkdir -p "$src" "$b"
        git -C "$WINE" archive "$WINE_COMMIT" | tar x -C "$src"
        (cd "$src" && tools/make_specfiles >/dev/null)
        local patch
        # The source is a fresh copy of the pinned Wine, so a patch that needs fuzz is out of date:
        # fail rather than apply hunks at a guessed position.
        for patch in "$ROOT/patches/wine/"*.patch; do patch -d "$src" -p1 --fuzz=0 < "$patch"; done
        cp "$src/dlls/ucrtbase/ucrtbase.spec" "$src/dlls/ucrtbase/ucrtbs64.spec"
        (cd "$src" && autoreconf -f)
        (cd "$src/dlls/winevulkan" && python3 make_vulkan -x vk.xml -X video.xml)
        printf '%s\n' "$fingerprint" > "$src/.bs-arm64-inputs"
    fi
    if [ ! -f "$b/Makefile" ]; then
        (cd "$b" && PATH="$TC/bin:$PATH" "$src/configure" --enable-archs=aarch64 --disable-tests \
            CROSSLDFLAGS="${WINE_REPRO_LDFLAGS[*]}" \
            --without-x --without-freetype --without-fontconfig --without-gstreamer --without-vulkan \
            --without-wayland --without-alsa --without-pulse --without-dbus --without-gnutls \
            --without-cups --without-sane --without-usb --without-v4l2 --without-krb5 \
            --without-netapi --without-opencl --without-pcap --without-sdl --without-udev \
            --without-unwind --without-gphoto > configure.log 2>&1) ||
            { echo "Wine runtime configure failed; see $b/configure.log" >&2; exit 1; }
    fi
    # configure test-links with CROSSLDFLAGS and -Wl,-WX; a flag lld-link rejects would quietly switch
    # Wine to MinGW-style linking, and the build would then fail later with a confusing make error.
    grep -q '^aarch64_TARGET *= *aarch64-windows *$' "$b/Makefile" ||
        { echo "Wine runtime is not configured for MSVC-style linking; see $b/configure.log" >&2; exit 1; }
    PATH="$TC/bin:$PATH" make -C "$b" -j"$JOBS" \
        dlls/ucrtbase/aarch64-windows/ucrtbs64.dll \
        dlls/vcruntime140/aarch64-windows/vcruntime140.dll \
        dlls/msvcp140/aarch64-windows/msvcp140.dll > "$b/build.log" 2>&1 ||
        { tail -40 "$b/build.log" >&2; exit 1; }
    cp "$b/dlls/ucrtbase/aarch64-windows/ucrtbs64.dll" "$OUT/"
    cp "$b/dlls/vcruntime140/aarch64-windows/vcruntime140.dll" "$OUT/"
    cp "$b/dlls/msvcp140/aarch64-windows/msvcp140.dll" "$OUT/"
    python3 "$ROOT/src/wine-runtime/verify.py" "$OUT"
}

wine_pe_flags() { # <module source dir>
    local res
    res=$($CC -print-resource-dir)
    echo "-O2 -nostdinc -isystem $res/include -I $1 -I $WINE/include -I $WINE/include/msvcrt -I $WINE_TOOLS/include" \
         "-D__WINESRC__ -D_UCRT -D_WIN32_WINNT=0xa00 -DWINE_NO_TRACE_MSGS -fno-builtin -fms-extensions -Wno-everything"
}

# Import library for a Wine dll, generated from its .spec (exports Wine-internal symbols).
wine_import_lib() { # <module> <out.a>
    local def=$OBJ/$1.def
    "$WINE_TOOLS/tools/winebuild/winebuild" --def -m64 --target aarch64-windows -E "$WINE/dlls/$1/$1.spec" -o "$def"
    "$DLLTOOL" -m arm64 -d "$def" -l "$2"
}

step_lsteamclient() {
    log "lsteamclient_a64.dll"
    local src=$PROTON/lsteamclient o=$OBJ/lsteamclient flags
    mkdir -p "$o"
    flags="$(wine_pe_flags "$src") -DSTEAM_API_EXPORTS -Dprivate=public -Dprotected=public"
    for f in "$src"/*.c; do
        echo "$CC -c $flags '$f' -o '$o/$(basename "$f").o'"
    done | xargs -P"$JOBS" -I{} sh -c '{}'
    # shellcheck disable=SC2086
    $CC -c $flags -D__WINE_PE_BUILD "$WINE/dlls/winecrt0/unix_lib.c" -o "$o/unix_lib.o"
    { echo "LIBRARY lsteamclient_a64.dll"; echo EXPORTS
      grep -E '^[0-9@]+ +cdecl' "$src/lsteamclient.spec" | sed -E 's/^[0-9@]+ +cdecl +(-private +)?([A-Za-z0-9_]+).*/\2/'
    } > "$OBJ/lsteamclient.def"
    wine_import_lib ntdll "$OBJ/libntdll_wine.a"
    $CC -shared "${REPRO_LDFLAGS[@]}" -o "$OUT/lsteamclient_a64.dll" "$o"/*.o "$OBJ/lsteamclient.def" \
        -L"$OBJ" -lntdll_wine -luser32 -lws2_32
    mark_wine_builtin "$OUT/lsteamclient_a64.dll"
}

step_wineopenxr() {
    log "wineopenxr_a64.dll"
    local src=$PROTON/wineopenxr o=$OBJ/wineopenxr flags
    mkdir -p "$o"
    # EXTRADEFS of Proton's own build (-DWINE_NO_LONG_TYPES up to 11.0-2)
    flags="$(wine_pe_flags "$src") $(sed -n 's/^EXTRADEFS *= *//p' "$src/Makefile.in")"
    for f in openxr_loader.c loader_thunks.c; do
        # shellcheck disable=SC2086
        $CC -c $flags "$src/$f" -o "$o/$f.o"
    done
    # shellcheck disable=SC2086
    $CC -c $flags -D__WINE_PE_BUILD "$WINE/dlls/winecrt0/unix_lib.c" -o "$o/unix_lib.o"
    printf 'LIBRARY wineopenxr_a64.dll\nEXPORTS\nxrNegotiateLoaderRuntimeInterface\n__wineopenxr_GetVulkanInstanceExtensions\n__wineopenxr_GetVulkanDeviceExtensions\nwineopenxr_init_registry\n' \
        > "$OBJ/wineopenxr.def"
    wine_import_lib ntdll "$OBJ/libntdll_wine.a"
    wine_import_lib winevulkan "$OBJ/libwinevulkan_wine.a"
    $CC -shared "${REPRO_LDFLAGS[@]}" -o "$OUT/wineopenxr_a64.dll" "$o"/*.o "$OBJ/wineopenxr.def" \
        -L"$OBJ" -lwinevulkan_wine -lntdll_wine -ldxgi -ladvapi32 -luser32
    mark_wine_builtin "$OUT/wineopenxr_a64.dll"
}

step_steam_api() {
    log "steam_api64.dll"
    local src=$ROOT/src/steam-api o=$OBJ/steam-api sdk=$PROTON/lsteamclient/steamworks_sdk_161
    mkdir -p "$o/inc"
    ln -sfn "$sdk" "$o/inc/steam"
    python3 "$src/gen.py" "$PROTON/lsteamclient" "$o"
    python3 "$src/gen_sdk_inline.py" "$sdk/steamnetworkingtypes.h" "$o/sdk_inline_impl.inc"
    # Size matters: BSIPA's anti-piracy check rejects any file named '*steam*' of 350 KB or
    # more in the game folder. No C++ runtime, no exceptions/RTTI, -Os, stripped.
    # STEAM_API_CFLAGS=-DSHIM_TRACE_CALLS: debug build that logs every flat call
    local flags=(-Os -fno-exceptions -fno-rtti -I"$o/inc" -I"$src" -I"$o" -Wall -Wno-unused-parameter -Wno-unused-function -Wno-pragma-pack -Wno-unknown-pragmas ${STEAM_API_CFLAGS:-})
    $CXX -c "${flags[@]}" "$o/flat_generated.cpp" -o "$o/flat_generated.o"
    $CXX -c "${flags[@]}" "$src/steam_api_core.cpp" -o "$o/steam_api_core.o"
    $CXX -c "${flags[@]}" "$src/steam_api_helpers.cpp" -o "$o/steam_api_helpers.o"
    $CXX -c "${flags[@]}" "$src/fpcr_fix.cpp" -o "$o/fpcr_fix.o"
    $CXX -shared "${REPRO_LDFLAGS[@]}" -Os -s -static -o "$OUT/steam_api64.dll" "$o"/flat_generated.o "$o"/steam_api_core.o "$o"/steam_api_helpers.o "$o"/fpcr_fix.o
    local size
    size=$(stat -c %s "$OUT/steam_api64.dll")
    [ "$size" -lt $((350 * 1024)) ] || { echo "steam_api64.dll is $size bytes; must stay below 350 KB (BSIPA anti-piracy heuristic)" >&2; exit 1; }
    # Every function the SDK headers declare must be exported (games import them by name).
    python3 "$src/check_exports.py" "$OUT/steam_api64.dll" "$sdk"
}

step_openxr_loader() {
    log "openxr_loader.dll"
    local src=$DEPS/OpenXR-SDK b=$OBJ/openxr-loader
    patch_checkout "$src" "$OPENXR_SDK_COMMIT" "$ROOT/patches/openxr-loader/"*.patch
    mkdir -p "$b"
    cat > "$b/toolchain.cmake" <<EOF
set(CMAKE_SYSTEM_NAME Windows)
set(CMAKE_SYSTEM_PROCESSOR ARM64)
set(CMAKE_C_COMPILER $CC)
set(CMAKE_CXX_COMPILER $CXX)
set(CMAKE_RC_COMPILER $TC/bin/aarch64-w64-mingw32-windres)
set(CMAKE_FIND_ROOT_PATH $TC/aarch64-w64-mingw32)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF
    cmake -S "$src" -B "$b" -G Ninja -DCMAKE_TOOLCHAIN_FILE="$b/toolchain.cmake" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_SHARED_LINKER_FLAGS="${REPRO_LDFLAGS[*]}" \
        -DDYNAMIC_LOADER=ON -DBUILD_TESTS=OFF -DBUILD_API_LAYERS=OFF -DBUILD_CONFORMANCE_TESTS=OFF >/dev/null
    ninja -C "$b" openxr_loader >/dev/null
    cp "$b/src/loader/openxr_loader.dll" "$OUT/"
}

step_dxvk() {
    log "DXVK (dxgi.dll, d3d11.dll)"
    local src=$DXVK b=$OBJ/dxvk
    local p=$ROOT/patches/dxvk
    patch_checkout "$src" "$DXVK_COMMIT" \
        "$p/0001-libcxx-missing-includes.patch" \
        "subprojects/dxbc-spirv:$p/0002-dxbc-spirv-missing-include.patch" \
        "$p/0003-discard-resolved-msaa.patch" \
        "$p/0005-keep-loaded-msaa-targets.patch" \
        "$p/0006-msaa-store-makes-target-valid.patch" \
        "$p/0007-fdm-skip-per-eye-copies.patch"
    # One quoted Meson string per flag, so adding a second flag can't merge them into one argument.
    local meson_link_args
    meson_link_args=$(printf "'%s', " "${REPRO_LDFLAGS[@]}")
    meson_link_args=${meson_link_args%, }
    cat > "$OBJ/dxvk-cross-aarch64.txt" <<EOF
[binaries]
c = '$CC'
cpp = '$CXX'
ar = '$TC/bin/aarch64-w64-mingw32-ar'
strip = '$TC/bin/aarch64-w64-mingw32-strip'
windres = '$TC/bin/aarch64-w64-mingw32-windres'

[properties]
needs_exe_wrapper = true

[built-in options]
c_link_args = [$meson_link_args]
cpp_link_args = [$meson_link_args]

[host_machine]
system = 'windows'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
EOF
    # DXVK's subprojects (dxbc-spirv, libdisplay-info) are git submodules pinned by its commit, so
    # the build must use exactly those: fail rather than fetch a missing one from a wrap file, and
    # never prefer a libdisplay-info found on the system.
    [ -f "$b/build.ninja" ] || meson setup --cross-file "$OBJ/dxvk-cross-aarch64.txt" --buildtype release \
        --wrap-mode=nodownload --force-fallback-for=libdisplay-info -Dbuild_id=false "$b" "$src" >/dev/null
    ninja -C "$b" >/dev/null
    cp "$b/src/dxgi/dxgi.dll" "$b/src/d3d11/d3d11.dll" "$OUT/"
}

step_monoposixhelper() {
    log "MonoPosixHelper.dll"
    # zlib as bundled in Valve's Wine, compiled with Wine's own flags (-DFAR= -DZ_SOLO, configure.ac):
    # Wine ships only these sources, and Z_SOLO leaves out the gz* file API that needs the rest.
    # zlib-helper.c only uses deflate/inflate and sets its own zalloc/zfree, so Z_SOLO is enough.
    require_head "$WINE" "$WINE_COMMIT"
    require_sha256 "$DEPS/zlib-helper.c" "$UNITY_MONO_ZLIB_HELPER_SHA256"
    local z=$WINE/libs/zlib
    $CC -O2 -shared "${REPRO_LDFLAGS[@]}" -o "$OUT/MonoPosixHelper.dll" -I"$ROOT/src/monoposixhelper" -I"$z" -DHAVE_SYS_ZLIB \
        -DFAR= -DZ_SOLO "$DEPS/zlib-helper.c" "$z"/{adler32,crc32,deflate,inflate,inffast,inftrees,trees,zutil}.c
}

step_doorstop() {
    log "winhttp.dll (BSIPA Doorstop)"
    local src=$DEPS/bsipa/Doorstop/Proxy o=$OBJ/doorstop
    require_head "$DEPS/bsipa" "$BSIPA_COMMIT"
    mkdir -p "$o"
    python3 "$ROOT/src/doorstop/gen_proxy_arm64.py" "$src/proxy.c" "$o/proxy_arm64.c"
    $CC -O2 -fgnu89-inline -fno-builtin -shared "${REPRO_LDFLAGS[@]}" -nostdlib -Wl,--entry,DllMain \
        -DUNICODE -D_UNICODE -DNDEBUG -D_WINDOWS -D_USRDLL -DNOGDI \
        -I"$ROOT/src/doorstop/shim" -I"$src" -o "$OUT/winhttp.dll" \
        "$ROOT/src/doorstop/doorstop_arm64.c" "$ROOT/src/doorstop/compat.c" "$o/proxy_arm64.c" "$src/proxy.def" \
        -lkernel32 -luser32 -lshell32 -ladvapi32 -lshlwapi -lucrt
}

# The game's LIV SDK (mixed reality capture) P/Invokes LIV_Bridge, which only exists for x64.
# Without an ARM64 one, LIV.dll throws DllNotFoundException every frame.
step_liv_bridge() {
    log "LIV_Bridge.dll (stub)"
    $CC -shared "${REPRO_LDFLAGS[@]}" -Os -s -o "$OUT/LIV_Bridge.dll" "$ROOT/src/liv-bridge/liv_bridge.c"
}


# Harmony (via MonoMod.Core) has no default ABI for Windows ARM64 and refuses to patch.
# Use the unmodified upstream net452 DLL, including the Windows ARM64 ABI fix.
step_monomod() {
    log "MonoMod.Core $MONOMOD_CORE_VERSION (upstream package)"
    local src=$DEPS/monomod-core-$MONOMOD_CORE_VERSION pkg
    mkdir -p "$src"
    pkg=$src/monomod.core.$MONOMOD_CORE_VERSION.nupkg
    fetch_file "https://api.nuget.org/v3-flatcontainer/monomod.core/$MONOMOD_CORE_VERSION/monomod.core.$MONOMOD_CORE_VERSION.nupkg" \
        "$pkg" "$MONOMOD_CORE_SHA256"
    python3 - "$pkg" "$OUT/MonoMod.Core.dll" "$src/LICENSE" <<'PY'
import sys, zipfile
from pathlib import Path
with zipfile.ZipFile(sys.argv[1]) as package:
    Path(sys.argv[2]).write_bytes(package.read('lib/net452/MonoMod.Core.dll'))
    Path(sys.argv[3]).write_bytes(package.read('LICENSE.txt'))
PY
}

# The DLLs a release ships; the installer needs all of them.
RELEASE_DLLS=(lsteamclient_a64.dll wineopenxr_a64.dll steam_api64.dll openxr_loader.dll dxgi.dll d3d11.dll
              MonoPosixHelper.dll winhttp.dll MonoMod.Core.dll LIV_Bridge.dll
              ucrtbs64.dll vcruntime140.dll msvcp140.dll)

# Release tarball in dist/: the DLLs, the installer, docs, the upstream
# licenses, and SOURCES.md (where the corresponding source is, for the LGPL parts).
step_package() {
    # The licenses and SOURCES.md come from these checkouts; they must be at the pins SOURCES.md names.
    require_head "$PROTON" "$PROTON_COMMIT"
    require_head "$WINE" "$WINE_COMMIT"
    require_head "$DXVK" "$DXVK_COMMIT"
    require_head "$DEPS/OpenXR-SDK" "$OPENXR_SDK_COMMIT"
    require_head "$DEPS/bsipa" "$BSIPA_COMMIT"
    local version=${BS_ARM64_VERSION:-$(git -C "$ROOT" describe --tags --always --dirty 2>/dev/null || echo dev)}
    local name=bs-arm64-$version-$PROTON_TAG dist=$ROOT/dist
    local stage=$dist/$name repo=${BS_ARM64_REPO_URL:-https://github.com/KShizuko/bs-arm64}
    # SOURCES.md and the release notes build GitHub links and `gh -R` arguments from it.
    [[ $repo =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && $repo != *.git ]] ||
        { echo "BS_ARM64_REPO_URL must be https://github.com/<owner>/<repo> (got '$repo')" >&2; exit 1; }
    local bs_range="${BS_VERSIONS%% *}"
    [ "${BS_VERSIONS%% *}" = "${BS_VERSIONS##* }" ] || bs_range="${BS_VERSIONS%% *}–${BS_VERSIONS##* }"
    log "package $name"
    # The manifest points every tested Proton version at the tarball named after PROTON_TAG
    case " $PROTON_TAGS " in *" $PROTON_TAG "*) ;; *) echo "PROTON_TAGS must include PROTON_TAG ($PROTON_TAG)" >&2; exit 1 ;; esac
    local f
    for f in "${RELEASE_DLLS[@]}"; do
        [ -f "$OUT/$f" ] || { echo "$OUT/$f missing; run the full build first" >&2; exit 1; }
    done
    # Every native DLL must be plain ARM64 (not another machine, not ARM64X/ARM64EC hybrids) and
    # carry zero link timestamps, which proves each link route got the reproducibility flag.
    python3 "$ROOT/src/check_dlls.py" "$OUT" "${RELEASE_DLLS[@]}"
    [ "$(stat -c %s "$OUT/steam_api64.dll")" -lt $((350 * 1024)) ] ||
        { echo "steam_api64.dll must stay below 350 KB (BSIPA anti-piracy heuristic)" >&2; exit 1; }
    python3 "$ROOT/src/wine-runtime/verify.py" "$OUT"

    rm -rf "${stage:?}" "$dist/$name.tar.gz" "$dist/$name.tar.gz.sha256"
    mkdir -p "$stage/licenses"
    for f in "${RELEASE_DLLS[@]}"; do cp "$OUT/$f" "$stage/"; done
    cp "$ROOT/install/bs-arm64.sh" "$ROOT/LICENSE" "$ROOT/README.md" "$stage/"
    # This build's pins: versions.env, with the lines proton/<tag>.env sets replaced by that file,
    # so the installer accepts only the Proton versions this tarball serves (PROTON_TAGS).
    python3 - "$ROOT/versions.env" ${PINS_OVERRIDE:+"$PINS_OVERRIDE"} > "$stage/versions.env" <<'PY'
import re, sys
from pathlib import Path
base = Path(sys.argv[1]).read_text()
if len(sys.argv) > 2:
    override = Path(sys.argv[2]).read_text()
    keys = set(re.findall(r'^([A-Z0-9_]+)=', override, re.M))
    base = ''.join(line for line in base.splitlines(True)
                   if not (m := re.match(r'([A-Z0-9_]+)=', line)) or m.group(1) not in keys)
    base += f'\n# Pins of this build (proton/{Path(sys.argv[2]).name})\n' + override
sys.stdout.write(base)
PY
    # The installer (install/bs_arm64, standard library only); VERSION is what `--version` prints
    cp -r "$ROOT/install/bs_arm64" "$stage/"
    rm -rf "$stage/bs_arm64/__pycache__"
    echo "$version" > "$stage/VERSION"
    cp -r "$ROOT/docs" "$stage/"

    local l=$stage/licenses
    cp "$PROTON/LICENSE" "$l/Proton-LICENSE"
    cp "$PROTON/LICENSE.proton" "$l/Proton-LICENSE.proton"
    cp "$PROTON/lsteamclient/LICENSE" "$l/Steamworks-SDK-LICENSE"
    cp "$WINE/LICENSE" "$l/Wine-LICENSE"
    cp "$WINE/COPYING.LIB" "$l/Wine-COPYING.LIB"
    cp "$WINE/libs/musl/COPYRIGHT" "$l/musl-COPYRIGHT"
    cp "$DXVK/LICENSE" "$l/DXVK-LICENSE"
    cp "$DXVK/subprojects/dxbc-spirv/LICENSE" "$l/dxbc-spirv-LICENSE"
    cp "$DXVK/subprojects/libdisplay-info/LICENSE" "$l/libdisplay-info-LICENSE"
    cp "$DEPS/OpenXR-SDK/LICENSE" "$l/OpenXR-SDK-LICENSE"
    cp "$WINE/libs/zlib/LICENSE" "$l/zlib-LICENSE"
    require_sha256 "$DEPS/mono-LICENSE" "$UNITY_MONO_LICENSE_SHA256"
    cp "$DEPS/mono-LICENSE" "$l/Mono-LICENSE"
    cp "$DEPS/bsipa/Doorstop/LICENSE" "$l/Doorstop-LICENSE"
    cp "$DEPS/monomod-core-$MONOMOD_CORE_VERSION/LICENSE" "$l/MonoMod-LICENSE"
    cp "$TC/LICENSE.TXT" "$l/llvm-mingw-LICENSE.TXT"

    local rev
    # SOURCES.md is the source offer for the LGPL parts: it must name the real commit.
    rev=$(git -C "$ROOT" rev-parse HEAD) ||
        { echo "can't read this repository's commit (git worktree, or rootless Docker?)" >&2; exit 1; }
    local toolchain
    toolchain=$("$CC" --version | head -1)
    cat > "$stage/SOURCES.md" <<EOF
# Corresponding source

The native binaries in this release were built by \`build.sh\` from these exact sources.
MonoMod.Core is the unmodified DLL from its pinned upstream NuGet package. Each upstream
license is in \`licenses/\`; this project's own code is MIT (\`LICENSE\`).

| Component | Source |
|---|---|
| bs-arm64 (build script, patches, steam_api64, LIV_Bridge stub, installer) | $repo/tree/$rev |
| Proton $PROTON_TAG (lsteamclient, wineopenxr, Steamworks SDK headers) | https://github.com/ValveSoftware/Proton/tree/$PROTON_COMMIT |
| Wine, Proton's fork (private C++ runtime, winecrt0, headers, widl, winebuild; patches/wine includes upstream $WINE_CXX_EH_FIX) | https://github.com/ValveSoftware/wine/tree/$WINE_COMMIT |
| musl (statically linked into the private Wine runtime) | https://github.com/ValveSoftware/wine/tree/$WINE_COMMIT/libs/musl |
| DXVK, Proton's fork, with its submodules | https://github.com/ValveSoftware/dxvk/tree/$DXVK_COMMIT |
| OpenXR-SDK $OPENXR_SDK_TAG | https://github.com/KhronosGroup/OpenXR-SDK/tree/$OPENXR_SDK_COMMIT |
| zlib, as bundled in Valve's Wine (\`libs/zlib\`) | https://github.com/ValveSoftware/wine/tree/$WINE_COMMIT/libs/zlib |
| Mono \`support/zlib-helper.c\` (Unity's fork) | https://github.com/Unity-Technologies/mono/blob/$UNITY_MONO_COMMIT/support/zlib-helper.c |
| BSIPA's Doorstop | https://github.com/nike4613/BeatSaber-IPA-Reloaded/tree/$BSIPA_COMMIT/Doorstop |
| MonoMod.Core $MONOMOD_CORE_VERSION (unmodified NuGet net452 DLL, package SHA256 $MONOMOD_CORE_SHA256) | https://github.com/MonoMod/MonoMod/tree/$MONOMOD_COMMIT |
| llvm-mingw, $toolchain (toolchain; statically linked runtime parts), from Valve's Proton SDK image \`$PROTONSDK_IMAGE\` | built by Valve from https://github.com/ValveSoftware/Proton/tree/$PROTON_COMMIT/docker |

The changes to upstream code are the patches in \`patches/\` of the bs-arm64 tree above.
To rebuild, run \`./sdk-build.sh\` there (see docs/BUILD.md).
EOF

    (cd "$stage" && find . -type f | sed 's|^\./||' | LC_ALL=C sort | xargs -d '\n' sha256sum > "$dist/SHA256SUMS.tmp")
    mv "$dist/SHA256SUMS.tmp" "$stage/SHA256SUMS"
    # Byte-reproducible for one commit and version, so a release can be rebuilt and compared. The
    # format is pinned because pax would record access and change times; modes are normalised
    # because the builder's umask and setgid parent directories would otherwise leak into them.
    tar -C "$dist" --format=gnu --sort=name --owner=0 --group=0 --numeric-owner \
        --mtime="@$SOURCE_DATE_EPOCH" --mode='a-st,u=rwX,go=rX' -cf - "$name" |
        gzip -n -9 > "$dist/$name.tar.gz.tmp"
    mv "$dist/$name.tar.gz.tmp" "$dist/$name.tar.gz"
    (cd "$dist" && sha256sum "$name.tar.gz" > "$name.tar.gz.sha256")

    # Read by BSManager: which Proton and Beat Saber versions this release was tested with, and the
    # tarball for each Proton version. Written whole from every pin set (versions.env and
    # proton/*.env), so it is the same whichever build is packaged, and in any order.
    local proton_list
    proton_list=$(python3 - "$ROOT" "$dist/bs-arm64-manifest.json" "$version" \
                  "$UNITY_VERSIONS" "$BS_VERSIONS" "$BSIPA_VERSIONS" <<'PY'
import json, re, sys
from pathlib import Path
root, path, version, unity, bs, bsipa = sys.argv[1:]

def pins(file):
    return {key: value.strip('"') for key, value in re.findall(r'^([A-Z0-9_]+)=(.*)$', file.read_text(), re.M)}

default = pins(Path(root, "versions.env"))
versions = {}
for file in [Path(root, "versions.env"), *sorted(Path(root, "proton").glob("*.env"))]:
    env = pins(file)
    artifact = f"bs-arm64-{version}-{env['PROTON_TAG']}.tar.gz"
    for tag in (env.get("PROTON_TAGS") or env["PROTON_TAG"]).split():
        if tag in versions:
            sys.exit(f"{file}: {tag} is already served by {versions[tag]['artifact']}")
        versions[tag] = {"artifact": artifact}
# "proton": the default build's Proton version (read by older BSManager versions)
Path(path).write_text(json.dumps({"version": version, "proton": default["PROTON_TAG"],
                                  "protonVersions": versions, "unityVersions": unity.split(),
                                  "bsVersions": bs.split(), "bsipaVersions": bsipa.split()}, indent=2) + "\n")
print(", ".join(f"`{tag}` ({entry['artifact']})" for tag, entry in versions.items()))
PY
)

    cat > "$dist/RELEASE_NOTES.md" <<EOF
Runs Beat Saber **$bs_range** as a native Windows ARM64 program under ARM64 Proton (tested on the
Steam Frame) instead of emulating the x64 build with FEX.

## Works with

| | |
|---|---|
| Proton | Steam's "Proton 11.0 (ARM64)", tested versions only: $proton_list |
| Beat Saber | **$bs_range** (Unity ${UNITY_VERSIONS// /, }), e.g. a BSManager instance; the installer refuses other Unity engines |
| VR | SteamVR (OpenXR) |
| Mods | BSIPA ${BSIPA_VERSIONS// / or } with Harmony mods (upstream tested on 1.41.1–1.44.1: SiraUtil, BSML, SongCore, BS Utils, CustomSabersLite, HitScoreVisualizer) |

Check your Proton version before installing; it must print one of these (with an \`-arm64\` suffix):

\`\`\`sh
cut -d' ' -f2 ~/.steam/steam/steamapps/common/"Proton 11.0 (ARM64)"/version
\`\`\`

The installer refuses any other Proton version, because the Steam and OpenXR libraries talk directly to
that Proton's own libraries. When Steam updates Proton to a version not listed here, wait for a
release that lists it. GE-Proton isn't supported.

## Install

Install by hand. The ARM64 tab of upstream's Steam Frame BSManager fork installs upstream's
releases, not this one.

Work on a **copy** of your instance (BSManager can duplicate instances).

Download the tarball for your Proton version (above), then:

\`\`\`sh
tar xf $name.tar.gz && cd $name   # e.g. the one for ${PROTON_TAGS// /, }
./bs-arm64.sh install ~/.local/share/BSManager/BSInstances/<copy>   # also downloads the Unity player etc.
./bs-arm64.sh launch  ~/.local/share/BSManager/BSInstances/<copy>
./bs-arm64.sh uninstall ~/.local/share/BSManager/BSInstances/<copy> # restores the x64 files
\`\`\`

For a bug report, paste the output of \`./bs-arm64.sh doctor <instance>\`.

Without mod support: \`install --no-mods\` (engine only), or \`launch --no-mods\` to start one
time without mods. If you (re)install BSIPA afterwards, run \`install\` again. See \`docs/INSTALL.md\` for every file it
touches.

## Check this release

The tarballs and the manifest carry a build-provenance attestation from this repository's
release workflow. Download them from this release page, then:

\`\`\`sh
sha256sum -c <tarball>.sha256
gh attestation verify <tarball> -R ${repo#https://github.com/} \\
  --signer-workflow ${repo#https://github.com/}/.github/workflows/release.yml \\
  --source-ref refs/heads/master --deny-self-hosted-runners
\`\`\`

## Known issues

- If the headset goes into standby while SiraUtil restarts the XR session at startup, the game stays
  on a black screen. Keep the headset on while the game starts.
- Burst code runs as managed code (no ARM64 Burst library). LIV capture isn't available.

## Not included

The Unity ARM64 player and Unity's OpenXR plugin aren't redistributable. The
installer downloads them from their official sources. The fixed, private Wine C++ runtime is included
and installs beside the ARM64 game; no Microsoft runtime download or BSM changes are needed.
Corresponding source for the binaries:
\`SOURCES.md\`, built from $repo/tree/$rev.

Unofficial project, not affiliated with Beat Games or Valve.
EOF
    ls -la "$dist"
}

ALL=(fetch wine-tools lsteamclient wineopenxr steam-api openxr-loader dxvk monoposixhelper doorstop monomod
     liv-bridge wine-runtime)
STEPS=("$@")
[ ${#STEPS[@]} -eq 0 ] && STEPS=("${ALL[@]}")
for s in "${STEPS[@]}"; do
    if [ "$s" = all ]; then
        for a in "${ALL[@]}"; do "step_${a//-/_}"; done
    else
        "step_${s//-/_}"
    fi
done
[ "${STEPS[*]}" = package ] && exit 0
log "done"
ls -la "$OUT"
