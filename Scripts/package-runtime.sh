#!/usr/bin/env bash
#
# package-runtime.sh — zips the built runtime into distributable archives.
#
# Output (default: Runtime/dist):
#   LegacyKitRuntime.zip        runtime assets downloaded by Portal
#                               (dylibs/, fonts/, host/CompatibilityHost.gz,
#                               DefaultOptions.txt)
#   LegacyCore.xcframework.zip  the full built XCFramework
#
set -euo pipefail

LEGACYKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="${1:-$LEGACYKIT_ROOT/Runtime/dist}"
RESOURCES="$LEGACYKIT_ROOT/Runtime/Resources"
XCFRAMEWORK="$LEGACYKIT_ROOT/Runtime/LegacyCore.xcframework"

[ -d "$RESOURCES" ] || { echo "missing $RESOURCES" >&2; exit 1; }
[ -d "$XCFRAMEWORK" ] || { echo "missing $XCFRAMEWORK — run build-xcframework.sh first" >&2; exit 1; }
command -v zip >/dev/null 2>&1 || { echo "zip not found" >&2; exit 1; }

mkdir -p "$OUT_DIR"
rm -f "$OUT_DIR/LegacyKitRuntime.zip" "$OUT_DIR/LegacyCore.xcframework.zip"

( cd "$RESOURCES" && zip -rq -X "$OUT_DIR/LegacyKitRuntime.zip" . -x "*.DS_Store" -x "__MACOSX/*" )
( cd "$(dirname "$XCFRAMEWORK")" && zip -rq -X "$OUT_DIR/LegacyCore.xcframework.zip" "$(basename "$XCFRAMEWORK")" -x "*.DS_Store" -x "__MACOSX/*" )

ls -lh "$OUT_DIR"/*.zip
shasum -a 256 "$OUT_DIR"/*.zip
