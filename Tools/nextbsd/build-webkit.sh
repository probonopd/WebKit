#!/bin/sh
# =============================================================================
# Tools/nextbsd/build-webkit.sh: cross-build WebKit (WPE with the GNUstep API)
# for NextBSD, one phase at a time
# =============================================================================
#
# Runs in the nextbsd-toolchain container (clang/lld 19, cmake, ninja,
# python3, perl, ruby, gperf, unifdef and the build host's GLib tools), with
# the NextBSD GNUstep SDK unpacked at $NEXTBSD_SDK and
# nextbsd-webkit-support's and nextbsd-xlibre's artifacts staged into it.
# The configuration is the one that runs the browser on the XPS
# (nextbsd-webkit-support's hand-build/webkit-configure.sh), cross-compiled.
#
# A full build is longer than one GitHub-hosted job may run, so the workflow
# runs `build` in up to three jobs, carrying the build directory between
# them; ninja carries on where the last job stopped.
#
#   build-webkit.sh setup             stage the SDK environment checks
#   build-webkit.sh configure         cmake
#   build-webkit.sh build MINUTES     ninja for at most MINUTES; exit 0 when
#                                     the build is complete, 3 when time ran out
#   build-webkit.sh install DESTDIR   install into DESTDIR (under /System)
#
# Environment: NEXTBSD_SDK, T (amd64 | arm64), SRC (the WebKit checkout),
# BUILD (the build directory).
# =============================================================================

set -eu

: "${NEXTBSD_SDK:?set NEXTBSD_SDK to the GNUstep SDK}"
: "${T:?set T to amd64 or arm64}"
: "${SRC:?set SRC to the WebKit checkout}"
: "${BUILD:?set BUILD to the build directory}"

note() { echo "    - $*"; }
fail() { echo "FAIL: $*" >&2; exit 1; }

# The SDK's environment: its clang wrappers first on PATH, /System linked to
# its GNUstep tree (gnustep-config prints /System paths), pkg-config limited
# to its .pc files. WebKit's CMake gets absolute sysroot paths from pkg-config
# (PKG_CONFIG_SYSROOT_DIR) rather than relying on the wrapper's rewriting of
# -I/usr: CMake passes some include directories as `-isystem DIR`, which the
# wrapper does not rewrite.
# NEXTBSD_ENV_READY: the caller set the equivalent up itself (a NextBSD
# build host, whose own /System env.sh would refuse; Tools/nextbsd/xps-cross.sh).
if [ -z "${NEXTBSD_ENV_READY:-}" ]; then
    # shellcheck disable=SC1091
    . "$NEXTBSD_SDK/env.sh"
    unset CONFIG_SITE CPATH LIBRARY_PATH LD_LIBRARY_PATH
fi
export PKG_CONFIG=pkgconf
export PKG_CONFIG_SYSROOT_DIR="$NEXTBSD_SDK"
S="$NEXTBSD_SDK"

phase_setup() {
    local t
    for t in cmake ninja python3 perl ruby gperf unifdef glib-compile-resources pkgconf; do
        command -v "$t" >/dev/null || fail "$t is not on the build host"
    done
    clang --version | head -1
    note "SDK $S ($NEXTBSD_TARGET)"
    [ -f "$S/BUILD-INFO" ] && sed 's/^/      sdk: /' "$S/BUILD-INFO"
    for t in glib-2.0 libsoup-3.0 gstreamer-1.0 harfbuzz-icu libwebp epoxy gbm libxml-2.0 icu-uc; do
        note "pkgconf: $t $(pkgconf --modversion $t)"
    done
    [ -x /System/Library/Tools/gnustep-config ] || fail "no gnustep-config in the SDK's /System"
    note "gnustep-config --objc-flags: $(/System/Library/Tools/gnustep-config --objc-flags)"
}

phase_configure() {
    local icu="$S/usr/lib/system/libicucore.so"
    [ -e "$icu" ] || fail "no libicucore in the SDK"
    mkdir -p "$BUILD"
    # As hand-build/webkit-configure.sh on the XPS:
    #  - ICU is userland's single libicucore with unversioned symbols
    #    (U_DISABLE_RENAMING), headers in /usr/include/icucore;
    #  - WebRTC and media stream on, with the in-tree libwebrtc (its ALSA
    #    audio device is Linux-only; libevent and Opus come from
    #    nextbsd-webkit-support); Wayland and DRM platforms off (the
    #    GNUstep view uses the headless platform);
    #  - GBM on: without it the web process only ever hands frames over in
    #    shared memory, which the UI process then copies on the CPU; with it
    #    they come as dma-bufs the GNUstep view shows through the X server;
    #  - the system allocator (bmalloc/libpas aren't ported to FreeBSD here);
    #  - installed under /System like the rest of GNUstep.
    cmake -S "$SRC" -B "$BUILD" -G Ninja \
        -DCMAKE_TOOLCHAIN_FILE="$SRC/Tools/nextbsd/toolchain.cmake" \
        -DPORT=WPE -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_FLAGS="-DU_DISABLE_RENAMING=1" -DCMAKE_CXX_FLAGS="-DU_DISABLE_RENAMING=1" \
        -DICU_INCLUDE_DIR="$S/usr/include/icucore" \
        -DICU_UC_LIBRARY_RELEASE="$icu" -DICU_I18N_LIBRARY_RELEASE="$icu" \
        -DICU_DATA_LIBRARY_RELEASE="$icu" \
        -DENABLE_WPE_PLATFORM_HEADLESS=ON -DENABLE_WPE_GNUSTEP_API=ON \
        -DENABLE_WPE_LEGACY_API=OFF -DENABLE_WPE_QT_API=OFF \
        -DENABLE_WPE_PLATFORM_WAYLAND=OFF -DENABLE_WPE_PLATFORM_DRM=OFF \
        -DUSE_GBM=ON -DUSE_LIBDRM=ON \
        -DENABLE_WEBDRIVER=OFF \
        -DUSE_GSTREAMER=ON -DENABLE_VIDEO=ON -DENABLE_WEB_AUDIO=ON \
        -DENABLE_MEDIA_SOURCE=ON -DENABLE_MEDIA_STREAM=ON -DENABLE_WEB_RTC=ON \
        -DENABLE_MEDIA_RECORDER=OFF -DENABLE_WEB_CODECS=OFF \
        -DENABLE_SPEECH_SYNTHESIS=OFF \
        -DUSE_AVIF=OFF -DUSE_JPEGXL=OFF -DUSE_WOFF2=OFF -DUSE_LCMS=OFF \
        -DENABLE_SPELLCHECK=OFF -DUSE_LIBHYPHEN=OFF \
        -DENABLE_INTROSPECTION=OFF -DENABLE_DOCUMENTATION=OFF \
        -DENABLE_JOURNALD_LOG=OFF -DUSE_LIBBACKTRACE=OFF \
        -DENABLE_BUBBLEWRAP_SANDBOX=OFF -DUSE_ATK=OFF -DUSE_FLITE=OFF \
        -DENABLE_GAMEPAD=OFF -DENABLE_WEBXR=OFF -DENABLE_MINIBROWSER=OFF \
        -DENABLE_API_TESTS=OFF -DENABLE_LAYOUT_TESTS=OFF -DDEVELOPER_MODE=OFF \
        -DUSE_SYSPROF_CAPTURE=OFF \
        -DUSE_SYSTEM_MALLOC=ON \
        -DCMAKE_INSTALL_PREFIX=/System \
        -DCMAKE_INSTALL_LIBDIR=Library/Libraries \
        -DCMAKE_INSTALL_INCLUDEDIR=Library/Headers \
        "-DCMAKE_INSTALL_DATADIR=Library/Application Support" \
        -DLIB_INSTALL_DIR=/System/Library/Libraries \
        -DEXEC_INSTALL_DIR=/System/Library/Tools \
        -DLIBEXEC_INSTALL_DIR=/System/Library/Libraries/wpe-webkit-2.0
}

# build MINUTES: ninja until done or out of time. A ninja stopped by timeout
# leaves a consistent build directory; the next job carries on from it.
phase_build() {
    local minutes="${1:?build needs a time limit in minutes}" rc=0
    [ -f "$BUILD/build.ninja" ] || fail "$BUILD is not configured"
    note "ninja for at most $minutes minutes, $(nproc) jobs"
    timeout -s INT -k 120 "${minutes}m" ninja -C "$BUILD" || rc=$?
    case $rc in
        0)   note "build complete"; touch "$BUILD/.nextbsd-complete"; return 0 ;;
        124|130) note "time limit reached; $(ninja -C "$BUILD" -n 2>/dev/null | grep -c '^\[' || true) steps left"; return 3 ;;
        *)   fail "ninja failed ($rc)" ;;
    esac
}

phase_install() {
    local dest="${1:?install needs a DESTDIR}"
    [ -f "$BUILD/.nextbsd-complete" ] || fail "the build is not complete"
    DESTDIR="$dest" cmake --install "$BUILD"
    # Everything under /System, nothing elsewhere.
    if (cd "$dest" && find . -mindepth 1 -maxdepth 1 ! -name System | grep .); then
        fail "WebKit installed outside /System"
    fi
    note "installed $(cd "$dest" && find . ! -type d | wc -l) files"
}

case "${1:-}" in
    setup)     phase_setup ;;
    configure) phase_configure ;;
    build)     phase_build "${2:-}" ;;
    install)   phase_install "${2:-}" ;;
    *)         fail "usage: build-webkit.sh setup|configure|build MINUTES|install DESTDIR" ;;
esac
