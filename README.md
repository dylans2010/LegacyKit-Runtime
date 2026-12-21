# LegacyKit Runtime

Prebuilt runtime for [LegacyKit](https://github.com/WSF-Team/Portal) (the
32-bit legacy app emulation layer used by Portal). Portal does **not** bundle
these files; it downloads the runtime assets only after the user enables
**Legacy App Support**.

## Contents

| Path | What it is |
|---|---|
| `Runtime/LegacyKitRuntime.zip` | Runtime assets downloaded by Portal: guest `dylibs/`, `fonts/`, `host/CompatibilityHost.gz` and `DefaultOptions.txt` |
| `Runtime/manifest.json` | Version, download URL, size and SHA-256 of the archives |
| `Runtime/LegacyCore.xcframework.zip` | Full built XCFramework (`ios-arm64`, `ios-arm64_x86_64-simulator`, `macos-arm64`) |
| `Runtime/host/CompatibilityHost` | ARM64 iOS compatibility-host executable (device) |
| `Scripts/` | Build scripts (`build-xcframework.sh`, `build-runtime.sh`, `build-stub.sh`, `build-host.sh`, `validate-runtime.sh`, `package-runtime.sh`, `update-upstream.sh`) |
| `LICENSES/` | Upstream license notices |

## Download URLs

- Runtime assets (used by Portal):
  `https://raw.githubusercontent.com/dylans2010/LegacyKit-Runtime/main/Runtime/LegacyKitRuntime.zip`
- Full XCFramework:
  `https://raw.githubusercontent.com/dylans2010/LegacyKit-Runtime/main/Runtime/LegacyCore.xcframework.zip`

## Build

The runtime is built from the vendored iDared32bit (touchHLE fork) sources
with `Scripts/build-xcframework.sh`, then the assets are packaged with
`Scripts/package-runtime.sh`. See `Runtime/manifest.json` for the current
version and checksums.

## Legal

- Upstream runtime: MPL-2.0 (see `LICENSES/`).
- Guest dylibs and fonts ship their own licenses under `LICENSES/`.
