# LegacyKit Build

## Components

| Component | Language | Built by |
|---|---|---|
| `LegacyCore` | Swift | SwiftPM / Xcode |
| `LegacyPackaging` | Swift (+ Zip 2.1.2 dep) | SwiftPM / Xcode |
| `LegacyRuntime` | Swift | SwiftPM / Xcode |
| `LegacyRuntimeC` | C (header only) | SwiftPM / Xcode |
| Runtime core | Rust + C (mGBA, SDL2) | `Scripts/build-xcframework.sh` |
| Compatibility host | C | `Scripts/build-host.sh` |

## Building the runtime core (required for execution)

```bash
cd LegacyKit
./Scripts/build-xcframework.sh
```

This runs `build-runtime.sh`, which:

1. Verifies `Runtime/Upstream` is present (re-run `update-upstream.sh` if not).
2. Injects `Runtime/ffi/legacykit_ffi.rs` into the vendored crate
   (`src/legacykit_ffi.rs` + `mod` registration in `lib.rs`).
3. Rewrites the crate's `crate-type` to `["staticlib", "rlib"]` — the upstream
   `cdylib` link fails on Apple targets because clang-built objects reference
   `___chkstk_darwin`, which only Apple's `libclang_rt` provides at final
   app-link time. LegacyKit consumes the static archive inside Xcode, where
   that runtime is linked automatically.
4. Exports `CMAKE_POLICY_VERSION_MINIMUM=3.5` — CMake ≥ 4.0 removed support
   for the `cmake_minimum_required < 3.5` declarations in the vendored
   SDL/mgba forks.
5. Runs `cargo build --release --lib --features static` for three targets:
   `aarch64-apple-ios` (device), `aarch64-apple-ios-sim` and
   `x86_64-apple-ios` (simulator slices for Apple Silicon and Intel).
   macOS is intentionally not built — the SDL macOS backend needs Carbon /
   HIToolbox frameworks that cannot be linked from an iOS-only package, so
   the `macos-arm64` slice stays a stub and `LegacyRuntime` reports
   unavailable on macOS.

Cargo's `staticlib` output is self-contained — it already bundles the Rust
code, vendored SDL2, the mGBA ARM interpreter wrapper, image/font wrappers,
and the `legacykit_*` FFI shim. `build-xcframework.sh` therefore derives each
slice directly from `libtouchHLE.a` (no `libtool` merge — that would
duplicate symbols) and generates `Info.plist` from the slice list.

Slice layout (matching `xcodebuild -create-xcframework` conventions — SwiftPM
rejects separate per-arch libraries for one platform+variant):

| Slice | Contents |
|---|---|
| `ios-arm64` | `aarch64-apple-ios` device build |
| `ios-arm64_x86_64-simulator` | `lipo` of `aarch64-apple-ios-sim` + `x86_64-apple-ios` |
| `macos-arm64` | stub (satisfies the SPM platform requirement; runtime unavailable on macOS) |

### Stub XCFramework (app builds)

`Runtime/LegacyCore.xcframework` is kept as stub implementations produced by
`Scripts/build-stub.sh` (~50 KB) when building Portal. This lets the package
resolve its binary target unconditionally while keeping Portal small — the
real runtime is distributed through the LegacyKit-Runtime repository and its
assets are downloaded on demand by `LegacyRuntimeInstaller`. The stub reports
`legacykit-stub-0` from `legacykit_runtime_version()`; `RuntimeBackendFactory.isAvailable`
treats anything not prefixed `legacykit-ffi` as unavailable and runtime APIs
throw `LegacyError.runtimeUnavailable`.

After running `build-xcframework.sh`, the iOS slices contain the real
~190 MB of libraries — publish them with `Scripts/package-runtime.sh` to the
LegacyKit-Runtime repository; do not bundle them in Portal. Restore the stub
with `./Scripts/build-stub.sh` before building Portal. Runtime assets live in
`Runtime/Resources/` and are zipped into `LegacyKitRuntime.zip` by
`package-runtime.sh`; they are not part of the SwiftPM target.

The vendored SDL2 code references GameController, CoreBluetooth, CoreHaptics
and libiconv. `LegacyRuntimeC` declares these via `linkerSettings` in
`Package.swift` so they propagate to any client (including Portal) — do not
remove them or iOS app links will fail with undefined `_GC*`/`_CB*`/`_CH*`/
`_iconv*` symbols.

Requirements:

- `rustup` (the script auto-installs missing targets)
- `cmake` (vendored SDL2 builds with it)
- Xcode CLT; ~6 GB free disk for toolchains + target dirs

`validate-runtime.sh` checks the XCFramework structure, per-slice
architectures, and the `legacykit_*` symbols.

Note: linker warnings like "object file was built for newer 'iOS' version
(27.3) than being linked (16.0)" come from the vendored SDL fork pinning the
SDK version as its deployment target. They are benign — the final binary's
minimum version is set by the host app — but track upstream if stricter
warnings are needed.

## Building the host executable

```bash
./Scripts/build-host.sh
```

Produces `Runtime/build/host/device/CompatibilityHost` and
`Runtime/build/host/simulator/CompatibilityHost` — thin ARM64 Mach-Os linked
against the XCFramework. Copy the device binary to
`Portal/Resources/CompatibilityHost` (or reference it in
`LKIPABuilder.HostExecutable`) to enable standalone packaging.

## Reproducibility

- Upstream is pinned: `Runtime/VERSION` records the git revision and
  submodule SHAs. `update-upstream.sh [rev]` re-vendors at a new revision and
  refreshes `VERSION`.
- `Cargo.lock` is vendored, so dependency versions are fixed.
- The FFI shim is injected deterministically at build time; it is also kept
  at `Runtime/ffi/legacykit_ffi.rs` for review.

## Without the runtime core

The committed stub XCFramework means the package always builds and links.
All analysis/packaging/UI functionality works regardless; `LegacyRuntime`
APIs and standalone host packaging report `LegacyError.runtimeUnavailable`
until `Scripts/build-xcframework.sh` has been run (and the app rebuilt —
Xcode caches binary artifacts under `DerivedData/*/SourcePackages/artifacts`,
so delete that directory if a stale stub seems to persist).

## CI notes

- Cache `~/.cargo` and `Runtime/build/` between runs.
- `swift build` / `swift test` validate the Swift targets on macOS.
- `xcodebuild -scheme LegacyKit -destination 'generic/platform=iOS Simulator'
  build` validates the iOS build of the package.
