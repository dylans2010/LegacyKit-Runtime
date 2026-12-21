#!/usr/bin/env bash
#
# update-upstream.sh — refreshes the vendored upstream iDared32bit sources at
# the pinned revision. Re-run only when intentionally updating the runtime;
# record the new revision in Runtime/VERSION afterwards.
#
set -euo pipefail

LEGACYKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM="$LEGACYKIT_ROOT/Runtime/Upstream"
REPO="https://github.com/iDared32bit-emu/iDared32bit.git"
PINNED_REVISION="570aedfc598385b049e5ffea08425ec886472046"

log() { printf '\033[1;34m[legacykit]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[legacykit] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

REV="${1:-$PINNED_REVISION}"

log "fetching upstream @ $REV"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
git clone --quiet "$REPO" "$TMP/upstream"
git -C "$TMP/upstream" checkout --quiet "$REV"
# Populate submodules (vendor/SDL fork, stb) at their pinned SHAs so the
# rsync below carries real sources, not empty submodule mount points.
git -C "$TMP/upstream" submodule update --init --recursive --quiet

# Preserve the LegacyKit FFI injection files.
[ -f "$UPSTREAM/src/legacykit_ffi.rs" ] && cp "$UPSTREAM/src/legacykit_ffi.rs" "$TMP/legacykit_ffi.rs" || true

rm -rf "$UPSTREAM"
mkdir -p "$UPSTREAM"
rsync -a --exclude .git --exclude target "$TMP/upstream/" "$UPSTREAM/"

# Re-inject FFI shim if it existed before.
if [ -f "$TMP/legacykit_ffi.rs" ]; then
    cp "$TMP/legacykit_ffi.rs" "$UPSTREAM/src/legacykit_ffi.rs"
    perl -0pi -e 's/(mod window;\n)/$1#[allow(dead_code)]\nmod legacykit_ffi;\n/' "$UPSTREAM/src/lib.rs" || true
fi

# Initialize submodules (vendor/SDL fork + stb) at pinned revisions.
log "initializing submodules"
git -C "$TMP/upstream" submodule status || true
# Record submodule pins before cleanup.
{
    echo "upstream_revision=$REV"
    git -C "$TMP/upstream" submodule status | awk '{print $2"="$1}' || true
} > "$LEGACYKIT_ROOT/Runtime/VERSION"

cat "$LEGACYKIT_ROOT/Runtime/VERSION"
log "upstream updated. Review changes, then run Scripts/build-xcframework.sh"
