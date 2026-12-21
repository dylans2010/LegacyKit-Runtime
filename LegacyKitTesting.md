# LegacyKit Testing

## Automated tests (`swift test` in `LegacyKit`)

16 tests, all passing on macOS:

| Suite | Coverage |
|---|---|
| `MachOParserTests` (8) | thin ARMv6/v7/v7s/ARM64 headers, fat/universal slice selection, encryption (`cryptid`) detection, `LC_LOAD_DYLIB`/`LC_VERSION_MIN_IPHONEOS` parsing, malformed magic, truncation |
| `LegacyZipTests` (4) | archive write→list round-trip, CRC-32 known vector (`"123456789"` → `0xCBF43926`), traversal rejection (`..`, absolute), normal-entry acceptance |
| `CompatibilityAnalyzerTests` (4) | ARMv7 → `.supported`, encrypted → `.unsupported`, ARM64 → `.native`, guest metadata extraction |

Fixtures are synthetic Mach-O binaries constructed in-test — no copyrighted
app binaries are distributed.

## Manual verification performed

- `swift build` (macOS) — clean.
- `swift test` — 16/16 pass.
- `xcodebuild -scheme LegacyKit -destination 'generic/platform=iOS
  Simulator' build` — **BUILD SUCCEEDED** (arm64 + x86_64 slices).
- ZIP writer output validated with system `unzip -l`.
- `Scripts/build-xcframework.sh` — **verified end-to-end**: builds the
  vendored touchHLE fork for `aarch64-apple-ios`, `aarch64-apple-ios-sim`
  and `x86_64-apple-ios`; produces a 3-slice XCFramework
  (`ios-arm64`, fat `ios-arm64_x86_64-simulator`, stub `macos-arm64`);
  `validate-runtime.sh` passes (archs + `legacykit_*` symbols present).
- Portal app build — **BUILD SUCCEEDED** for both
  `generic/platform=iOS Simulator` and `generic/platform=iOS` with the real
  XCFramework. `nm` confirms `_legacykit_run_guest`,
  `_legacykit_runtime_version`, `_legacykit_set_log_callback` and
  `_legacykit_SDL_main` are linked into `Portal.debug.dylib`.

## Not yet verified

- **On-device / simulator guest execution**: the runtime core links and the
  FFI symbols resolve, but no guest application has been run end-to-end.
  `legacykit_run_guest` expects to be called from a thread where the SDL
  host UI loop is active; that contract is implemented in
  `NativeRuntimeBackend` but has not been exercised with a real IPA.
- **Touch input / rendering**: untested — requires a running guest.
- **Compatibility host IPA**: `LKIPABuilder` produces the bundle structure
  and `Scripts/build-host.sh` compiles the host executable, but a generated
  IPA has not been installed and launched on a device.

## Suggested test additions when a device is available

- Integration test: `legacykit_run_guest` on `tests/TestApp.app` (upstream's
  own ARM32 test app, MPL-2.0, legally distributable).
- Lifecycle test: load → start → stop state transitions.
- Memory isolation test: guest OOB access faults without host corruption.
- IPA round-trip: `prepare` → install on device → guest renders.
