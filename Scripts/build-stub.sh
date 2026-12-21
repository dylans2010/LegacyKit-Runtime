#!/usr/bin/env bash
#
# build-stub.sh — builds Runtime/LegacyCore.xcframework containing stub
# implementations of the legacykit_* FFI symbols for every supported slice.
#
# The stub lets the Swift package resolve its binary target unconditionally,
# so Portal and `swift build`/`swift test` work before the real Rust runtime
# has been compiled. Scripts/build-xcframework.sh overwrites the same
# directory with the real libraries. Slice layout matches what
# build-xcframework.sh produces (simulator archs lipo-combined).
#
set -euo pipefail

LEGACYKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_XCFRAMEWORK="$LEGACYKIT_ROOT/Runtime/LegacyCore.xcframework"
STUB_C="$LEGACYKIT_ROOT/Runtime/stubs/legacykit_stub.c"
HEADER="$LEGACYKIT_ROOT/Sources/LegacyRuntimeC/include/legacykit_runtime.h"

log() { printf '\033[1;34m[legacykit]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[legacykit] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

SDK_IPHONEOS="$(xcrun --sdk iphoneos --show-sdk-path)"
SDK_IPHONESIM="$(xcrun --sdk iphonesimulator --show-sdk-path)"
SDK_MACOS="$(xcrun --sdk macosx --show-sdk-path)"

compile_stub() { # triple sdk out.a
    local obj lib
    obj="$(mktemp -t legacykit_stub).o"
    lib="$(mktemp -t legacykit_stub).a"
    xcrun clang -target "$1" -isysroot "$2" -O2 -fPIC \
        -I"$LEGACYKIT_ROOT/Sources/LegacyRuntimeC/include" \
        -c "$STUB_C" -o "$obj"
    libtool -static -o "$lib" "$obj"
    cp "$lib" "$3"
    chmod u+w "$3"
    rm -f "$obj" "$lib"
}

write_headers() { # dest-dir
    mkdir -p "$1/Headers"
    cat > "$1/Headers/module.modulemap" <<'EOF'
module LegacyRuntimeCore {
    header "legacykit_runtime.h"
    export *
}
EOF
    cp "$HEADER" "$1/Headers/legacykit_runtime.h"
}

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

compile_stub arm64-apple-ios        "$SDK_IPHONEOS"  "$TMP/ios-arm64.a"
compile_stub arm64-apple-ios-simulator "$SDK_IPHONESIM" "$TMP/sim-arm64.a"
compile_stub x86_64-apple-ios-simulator "$SDK_IPHONESIM" "$TMP/sim-x86_64.a"
compile_stub arm64-apple-macosx     "$SDK_MACOS"     "$TMP/macos-arm64.a"

rm -rf "$OUT_XCFRAMEWORK"
mkdir -p "$OUT_XCFRAMEWORK"

IOS="$OUT_XCFRAMEWORK/ios-arm64"
SIM="$OUT_XCFRAMEWORK/ios-arm64_x86_64-simulator"
MAC="$OUT_XCFRAMEWORK/macos-arm64"

write_headers "$IOS";  cp "$TMP/ios-arm64.a"  "$IOS/libLegacyRuntimeCore.a"
write_headers "$SIM";  lipo -create "$TMP/sim-arm64.a" "$TMP/sim-x86_64.a" \
    -output "$SIM/libLegacyRuntimeCore.a"; chmod u+w "$SIM/libLegacyRuntimeCore.a"
write_headers "$MAC";  cp "$TMP/macos-arm64.a" "$MAC/libLegacyRuntimeCore.a"

# Same Info.plist shape build-xcframework.sh generates.
PLIST="$OUT_XCFRAMEWORK/Info.plist"
{
cat <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>AvailableLibraries</key>
    <array>
        <dict>
            <key>BinaryPath</key><string>libLegacyRuntimeCore.a</string>
            <key>HeadersPath</key><string>Headers</string>
            <key>LibraryIdentifier</key><string>ios-arm64</string>
            <key>LibraryPath</key><string>libLegacyRuntimeCore.a</string>
            <key>SupportedArchitectures</key>
            <array><string>arm64</string></array>
            <key>SupportedPlatform</key><string>ios</string>
        </dict>
        <dict>
            <key>BinaryPath</key><string>libLegacyRuntimeCore.a</string>
            <key>HeadersPath</key><string>Headers</string>
            <key>LibraryIdentifier</key><string>ios-arm64_x86_64-simulator</string>
            <key>LibraryPath</key><string>libLegacyRuntimeCore.a</string>
            <key>SupportedArchitectures</key>
            <array><string>arm64</string><string>x86_64</string></array>
            <key>SupportedPlatform</key><string>ios</string>
            <key>SupportedPlatformVariant</key><string>simulator</string>
        </dict>
        <dict>
            <key>BinaryPath</key><string>libLegacyRuntimeCore.a</string>
            <key>HeadersPath</key><string>Headers</string>
            <key>LibraryIdentifier</key><string>macos-arm64</string>
            <key>LibraryPath</key><string>libLegacyRuntimeCore.a</string>
            <key>SupportedArchitectures</key>
            <array><string>arm64</string></array>
            <key>SupportedPlatform</key><string>macos</string>
        </dict>
    </array>
    <key>CFBundlePackageType</key><string>XFWK</string>
    <key>XCFrameworkFormatVersion</key><string>1.0</string>
</dict>
</plist>
EOF
} > "$PLIST"

log "stub XCFramework written to $OUT_XCFRAMEWORK"
