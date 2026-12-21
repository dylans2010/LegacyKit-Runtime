#!/usr/bin/env bash
#
# build-host.sh — builds the minimal ARM64 compatibility-host executable that
# LKIPABuilder embeds into standalone legacy IPAs.
#
# The host executable is a thin Mach-O that:
#   1. Locates LegacyResources/OriginalApplication inside its own bundle.
#   2. Reads LegacyConfiguration.plist.
#   3. Calls SDL_UIKitRunApp -> legacykit_run_guest (Rust core).
#
# This script compiles the C launcher against the built XCFramework slices.
# Produces:
#   Runtime/build/host/CompatibilityHost           (arm64 iOS device)
#   Runtime/build/host-sim/CompatibilityHost       (arm64 simulator)
#
set -euo pipefail

LEGACYKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
XCFRAMEWORK="$LEGACYKIT_ROOT/Runtime/LegacyCore.xcframework"
HOST_SRC="$LEGACYKIT_ROOT/Runtime/host/CompatibilityHost.m"
OUT_DIR="$LEGACYKIT_ROOT/Runtime/build/host"

log() { printf '\033[1;34m[legacykit]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[legacykit] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ -d "$XCFRAMEWORK" ] || die "XCFramework missing — run Scripts/build-xcframework.sh first"
[ -f "$HOST_SRC" ] || die "host source missing at $HOST_SRC"

COMMON_FRAMEWORKS="-framework Foundation -framework UIKit -framework QuartzCore -framework OpenGLES -framework AVFoundation -framework CoreMedia -framework CoreVideo -framework AudioToolbox -framework CoreAudio -framework GameController -framework CoreBluetooth -framework CoreHaptics -framework CoreMotion -framework Metal -framework CoreGraphics"

build_slice() {
    local sdk="$1" target="$2" outdir="$3" label="$4"
    local sdkpath lib
    sdkpath="$(xcrun --sdk "$sdk" --show-sdk-path)"
    if [ "$sdk" = "iphoneos" ]; then
        lib="$XCFRAMEWORK/ios-arm64/libLegacyRuntimeCore.a"
    else
        lib="$XCFRAMEWORK/ios-arm64_x86_64-simulator/libLegacyRuntimeCore.a"
    fi
    mkdir -p "$outdir"
    xcrun -sdk "$sdk" clang \
        -target "$target" \
        -isysroot "$sdkpath" \
        -O2 \
        "$HOST_SRC" \
        "$lib" \
        -o "$outdir/CompatibilityHost" \
        $COMMON_FRAMEWORKS \
        -liconv -lc++ \
        || die "host build failed for $label"
    log "host built: $outdir/CompatibilityHost ($label)"
}

build_slice iphoneos arm64-apple-ios14.0 "$OUT_DIR/device" "iphoneos"
build_slice iphonesimulator arm64-apple-ios14.0-simulator "$OUT_DIR/simulator" "simulator"
