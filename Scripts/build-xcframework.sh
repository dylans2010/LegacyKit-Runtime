#!/usr/bin/env bash
#
# build-xcframework.sh — packages the built Rust static libraries into
# Runtime/LegacyCore.xcframework, an XCFramework SwiftPM can consume as a
# binary target.
#
# Layout produced:
#   Runtime/LegacyCore.xcframework/
#     Info.plist
#     ios-arm64/libLegacyRuntimeCore.a              (+ Headers/module map)
#     ios-arm64_x86_64-simulator/libLegacyRuntimeCore.a  (fat: arm64 + x86_64)
#     macos-arm64/libLegacyRuntimeCore.a
#
# NOTE: SwiftPM rejects an XCFramework that splits one platform+variant into
# multiple per-arch libraries ("equivalent library definitions"), so the two
# simulator architectures are lipo-combined into a single slice — the same
# layout xcodebuild -create-xcframework produces.
#
# cargo's `staticlib` crate-type already produces a self-contained archive
# (Rust code + vendored SDL2 + mgba + image wrappers + the LegacyKit FFI
# shim), so each slice is derived directly from libtouchHLE.a.
#
set -euo pipefail

LEGACYKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_DIR="$LEGACYKIT_ROOT/Runtime/build"
OUT_XCFRAMEWORK="$LEGACYKIT_ROOT/Runtime/LegacyCore.xcframework"

log() { printf '\033[1;34m[legacykit]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[legacykit] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

"$LEGACYKIT_ROOT/Scripts/build-runtime.sh"

SDK_IPHONEOS="$(xcrun --sdk iphoneos --show-sdk-path)"
SDK_IPHONESIM="$(xcrun --sdk iphonesimulator --show-sdk-path)"

# cargo's staticlib output already bundles every dependency (SDL2, mgba
# wrapper, image wrappers, the LegacyKit FFI shim), so no archive merging is
# required — merging the intermediate *.a files would duplicate symbols.
assemble() {
    local slice_name="$1"
    local dest="$OUT_XCFRAMEWORK/$slice_name"

    mkdir -p "$dest/Headers"

    # Module map so Swift can `import LegacyRuntimeCore`.
    cat > "$dest/Headers/module.modulemap" <<'EOF'
module LegacyRuntimeCore {
    header "legacykit_runtime.h"
    export *
}
EOF
    cp "$LEGACYKIT_ROOT/Sources/LegacyRuntimeC/include/legacykit_runtime.h" \
        "$dest/Headers/legacykit_runtime.h"

    log "slice $slice_name assembled at $dest"
}

copy_lib() { # target-triple dest-dir
    local release_dir="$BUILD_DIR/$1/release"
    [ -f "$release_dir/libtouchHLE.a" ] || die "missing $release_dir/libtouchHLE.a"
    cp "$release_dir/libtouchHLE.a" "$2/libLegacyRuntimeCore.a"
    chmod u+w "$2/libLegacyRuntimeCore.a"
}

# Build the stub XCFramework first: the macOS slice intentionally remains a
# stub (the SDL macOS backend requires Carbon/HIToolbox frameworks that cannot
# be linked from an iOS-only package), so `swift test`/macOS tooling link a
# small no-op library that reports the runtime as unavailable.
"$LEGACYKIT_ROOT/Scripts/build-stub.sh"

# Refresh only the iOS slices; the macos-arm64 stub from build-stub.sh stays.
rm -rf "$OUT_XCFRAMEWORK/ios-arm64" "$OUT_XCFRAMEWORK/ios-arm64_x86_64-simulator"
mkdir -p "$OUT_XCFRAMEWORK"

# Device slice: arm64 only.
assemble ios-arm64
copy_lib aarch64-apple-ios "$OUT_XCFRAMEWORK/ios-arm64"

# Simulator slice: fat archive combining arm64 + x86_64 (SPM requires a
# single library per platform+variant).
SIM_DEST="$OUT_XCFRAMEWORK/ios-arm64_x86_64-simulator"
assemble ios-arm64_x86_64-simulator
lipo -create \
    "$BUILD_DIR/aarch64-apple-ios-sim/release/libtouchHLE.a" \
    "$BUILD_DIR/x86_64-apple-ios/release/libtouchHLE.a" \
    -output "$SIM_DEST/libLegacyRuntimeCore.a"
chmod u+w "$SIM_DEST/libLegacyRuntimeCore.a"

# XCFramework Info.plist — generated from the slice list so identifiers and
# supported architectures stay in sync with what was actually built.
PLIST="$OUT_XCFRAMEWORK/Info.plist"
{
cat <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>AvailableLibraries</key>
    <array>
EOF
emit_slice() { # identifier platform arch... [simulator]
    local sim="${@: -1}"
    local archs=("${@:3:$#-3}")
    [ "$sim" = "simulator" ] || archs=("${@:3}")
cat <<EOF
        <dict>
            <key>BinaryPath</key><string>libLegacyRuntimeCore.a</string>
            <key>HeadersPath</key><string>Headers</string>
            <key>LibraryIdentifier</key><string>$1</string>
            <key>LibraryPath</key><string>libLegacyRuntimeCore.a</string>
            <key>SupportedArchitectures</key>
            <array>
EOF
    for a in "${archs[@]}"; do
        printf '                <string>%s</string>\n' "$a"
    done
cat <<EOF
            </array>
            <key>SupportedPlatform</key><string>$2</string>
$( [ "$sim" = "simulator" ] && printf '            <key>SupportedPlatformVariant</key><string>simulator</string>\n' )
        </dict>
EOF
}
emit_slice ios-arm64 ios arm64
emit_slice ios-arm64_x86_64-simulator ios arm64 x86_64 simulator
emit_slice macos-arm64 macos arm64
cat <<'EOF'
    </array>
    <key>CFBundlePackageType</key><string>XFWK</string>
    <key>XCFrameworkFormatVersion</key><string>1.0</string>
</dict>
</plist>
EOF
} > "$PLIST"

log "XCFramework written to $OUT_XCFRAMEWORK"
"$LEGACYKIT_ROOT/Scripts/validate-runtime.sh" || true
