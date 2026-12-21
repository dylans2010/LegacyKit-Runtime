#!/usr/bin/env bash
#
# validate-runtime.sh — sanity-checks the built LegacyCore.xcframework:
# structure, architectures, and required symbols.
#
set -euo pipefail

LEGACYKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
XCFRAMEWORK="$LEGACYKIT_ROOT/Runtime/LegacyCore.xcframework"

log() { printf '\033[1;34m[legacykit]\033[0m %s\n' "$*"; }
fail() { printf '\033[1;31m[legacykit] FAIL:\033[0m %s\n' "$*" >&2; exit 1; }

[ -d "$XCFRAMEWORK" ] || fail "XCFramework not found at $XCFRAMEWORK — run Scripts/build-xcframework.sh"
[ -f "$XCFRAMEWORK/Info.plist" ] || fail "missing Info.plist"
/usr/libexec/PlistBuddy -c "Print :XCFrameworkFormatVersion" "$XCFRAMEWORK/Info.plist" >/dev/null \
    || fail "invalid Info.plist"

for slice in ios-arm64 ios-arm64_x86_64-simulator macos-arm64; do
    lib="$XCFRAMEWORK/$slice/libLegacyRuntimeCore.a"
    [ -f "$lib" ] || fail "missing $lib"
    # Verify arch slices.
    archs="$(lipo -info "$lib" 2>/dev/null || true)"
    log "$slice: $archs"
    echo "$archs" | grep -Eq "arm64|x86_64" || fail "$slice has unexpected arch"
    # nm exits nonzero on LLVM-23-produced objects under older Xcode nm, so
    # capture its output with `|| true` before grepping.
    symbols="$(nm "$lib" 2>/dev/null || true)"
    for sym in legacykit_runtime_version legacykit_run_guest legacykit_set_log_callback; do
        grep -q "_$sym" <<<"$symbols" \
            || fail "$slice missing symbol $sym"
    done
    # Verify SDL + interpreter objects are present.
    grep -q "SDL_" <<<"$symbols" || log "warning: no SDL symbols found in $slice"
done

log "runtime validation passed"
