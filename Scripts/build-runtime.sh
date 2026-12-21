#!/usr/bin/env bash
#
# build-runtime.sh — builds the LegacyKit runtime core (vendored touchHLE /
# iDared32bit Rust crate) into static libraries for iOS device + simulator.
#
# Requirements:
#   - rustup with targets: aarch64-apple-ios, aarch64-apple-ios-sim
#   - cmake (vendored SDL2 builds via cmake)
#   - Xcode command line tools
#
# Output:
#   Runtime/build/<triple>/release/libtouchHLE.a
#   (plus the native static libs they depend on, e.g. libSDL2.a)
#
set -euo pipefail

LEGACYKIT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM="$LEGACYKIT_ROOT/Runtime/Upstream"
OUT_DIR="$LEGACYKIT_ROOT/Runtime/build"
# aarch64-apple-ios        -> iOS device (arm64)
# aarch64-apple-ios-sim    -> iOS Simulator (arm64)
# x86_64-apple-ios         -> iOS Simulator (x86_64, Intel Macs)
# (macOS uses the committed stub slice — the SDL macOS backend needs
#  frameworks like Carbon that cannot be linked from an iOS-only package)
TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios)

log() { printf '\033[1;34m[legacykit]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[legacykit] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ -f "$UPSTREAM/Cargo.toml" ] || die "upstream sources missing at $UPSTREAM — run Scripts/update-upstream.sh"

# Prefer rustup's cargo if present.
if command -v rustup >/dev/null 2>&1; then
    RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}"
    export PATH="$HOME/.cargo/bin:/opt/homebrew/opt/rustup/bin:$PATH"
fi
command -v cargo >/dev/null 2>&1 || die "cargo not found — install Rust via rustup (https://rustup.rs)"
command -v cmake >/dev/null 2>&1 || die "cmake not found (brew install cmake)"

# Ensure the iOS targets are installed.
for t in "${TARGETS[@]}"; do
    if ! rustup target list --installed 2>/dev/null | grep -qx "$t"; then
        log "installing Rust target $t"
        rustup target add "$t"
    fi
done

# Inject the LegacyKit FFI shim into the vendored crate (idempotent).
FFI_SRC="$LEGACYKIT_ROOT/Runtime/ffi/legacykit_ffi.rs"
FFI_DST="$UPSTREAM/src/legacykit_ffi.rs"
if [ -f "$FFI_SRC" ]; then
    cp "$FFI_SRC" "$FFI_DST"
    if ! grep -q "mod legacykit_ffi;" "$UPSTREAM/src/lib.rs"; then
        # Insert after the last `mod xxx;` line in the module list.
        perl -0pi -e 's/(mod window;\n)/$1#[allow(dead_code)]\nmod legacykit_ffi;\n/' "$UPSTREAM/src/lib.rs" \
            || die "failed to register legacykit_ffi module in lib.rs"
        grep -q "mod legacykit_ffi;" "$UPSTREAM/src/lib.rs" \
            || perl -0pi -e 's/(mod licenses;\n)/$1mod legacykit_ffi;\n/' "$UPSTREAM/src/lib.rs"
    fi
fi

# The crate ships `["cdylib", "staticlib", "rlib"]`. The cdylib link step fails
# on Apple targets because clang-compiled C objects reference ___chkstk_darwin,
# which is only provided by Apple's libclang_rt at final app-link time. LegacyKit
# consumes the static library inside Xcode, where that runtime is linked
# automatically — so build only staticlib + rlib and skip the cdylib link.
perl -0pi -e 's/crate-type = \[[^\]]*\]/crate-type = ["staticlib", "rlib"]/' \
    "$UPSTREAM/Cargo.toml"
grep -q 'crate-type = \["staticlib", "rlib"\]' "$UPSTREAM/Cargo.toml" \
    || die "failed to restrict crate-type in vendored Cargo.toml"

# Point the crates-io cmake patch at the vendored, locally patched cmake-rs
# fork in Runtime/vendor/cmake-rs (fixes x86_64-apple-ios being misdetected as
# a device target). Replaces the upstream git patch; idempotent.
perl -0pi -e 's{cmake = \{ git = '"'"'https://github\.com/iDared32bit-emu/cmake-rs'"'"', branch = "fix-iphone-build" \}}{cmake = { path = "../vendor/cmake-rs" }}' \
    "$UPSTREAM/Cargo.toml"
grep -q 'cmake = { path = "../vendor/cmake-rs" }' "$UPSTREAM/Cargo.toml" \
    || die "failed to repoint cmake patch in vendored Cargo.toml"
[ -f "$LEGACYKIT_ROOT/Runtime/vendor/cmake-rs/Cargo.toml" ] \
    || die "missing Runtime/vendor/cmake-rs — run Scripts/update-upstream.sh"
# Refresh Cargo.lock so the path patch is used.
(cd "$UPSTREAM" && cargo update -p cmake --quiet) || true

cd "$UPSTREAM"

# CMake >= 4.0 removed compatibility with cmake_minimum_required < 3.5, which
# the vendored SDL/mgba forks still declare. CMAKE_POLICY_VERSION_MINIMUM
# tells CMake to configure them anyway.
export CMAKE_POLICY_VERSION_MINIMUM="${CMAKE_POLICY_VERSION_MINIMUM:-3.5}"

for target in "${TARGETS[@]}"; do
    log "building touchHLE for $target"
    # --features static ensures vendored SDL2 is compiled in statically.
    CARGO_TARGET_DIR="$OUT_DIR" \
        cargo build --release --lib --target "$target" --features static \
        || die "cargo build failed for $target"
    log "done: $OUT_DIR/$target/release/libtouchHLE.a"
done

log "runtime core build complete"
