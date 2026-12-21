# LegacyKit Runtime

The complete [LegacyKit](https://github.com/WSF-Team/Portal) Swift package with
the **built** 32-bit legacy runtime (iDared32bit / touchHLE fork).

Portal keeps this runtime **out of the app**. When the user turns on
**Legacy App Support**, Portal shows "Installing Assets..." and downloads
`Runtime/LegacyKitRuntime.zip` from this repository, verifies its SHA-256, and
unpacks it to `<Application Support>/LegacyKit/Runtime`. From there Portal can
fully prepare a legacy app: the compatibility host, fonts and default options
are used to build a ready-to-run ARM64 compatibility app.

## What is in this repo

| Path | What it is |
|---|---|
| `Package.swift`, `Sources/`, `Tests/` | Full LegacyKit Swift package (can be used directly as a SwiftPM dependency) |
| `Runtime/LegacyCore.xcframework/` | Real built XCFramework (iOS device arm64, iOS simulator arm64, macOS stub) |
| `Runtime/LegacyCore.xcframework.zip` | Full three-slice built XCFramework archive, including the x86_64 simulator slice |
| `Runtime/LegacyKitRuntime.zip` | Runtime assets downloaded by Portal: `dylibs/`, `fonts/`, `host/CompatibilityHost.gz`, `DefaultOptions.txt` |
| `Runtime/Resources/` | Unpacked runtime assets used to create `LegacyKitRuntime.zip` |
| `Runtime/host/CompatibilityHost` | Built ARM64 iOS compatibility-host executable |
| `Runtime/Upstream/`, `Runtime/ffi`, `Runtime/vendor` | Vendored iDared32bit sources and FFI shim |
| `Runtime/manifest.json` | Version, URLs, sizes and SHA-256 hashes |
| `Scripts/` | `build-xcframework.sh`, `build-runtime.sh`, `build-host.sh`, `build-stub.sh`, `package-runtime.sh`, `validate-runtime.sh`, `update-upstream.sh` |
| `LICENSES/` | Upstream license notices |

## Download URLs

- Runtime assets (used by Portal):
  `https://raw.githubusercontent.com/dylans2010/LegacyKit-Runtime/main/Runtime/LegacyKitRuntime.zip`
- Full XCFramework archive:
  `https://raw.githubusercontent.com/dylans2010/LegacyKit-Runtime/main/Runtime/LegacyCore.xcframework.zip`

## Use as a Swift package

In Xcode, add the package repository URL:

```
https://github.com/dylans2010/LegacyKit-Runtime
```

Select the `LegacyKit` product. The package resolves its `LegacyRuntimeCore`
binary target from the built `Runtime/LegacyCore.xcframework` committed here.

To keep an app small, build it against the stub XCFramework
(`./Scripts/build-stub.sh` in a local copy) and download the runtime assets on
demand with `LegacyRuntimeInstaller.installIfNeeded()`.

## Rebuild from source

```bash
./Scripts/build-xcframework.sh   # builds real iOS slices
./Scripts/build-host.sh          # builds the ARM64 compatibility host
./Scripts/package-runtime.sh     # zips assets + xcframework
```

## Legal

- Upstream runtime: MPL-2.0 (see `LICENSES/MPL-2.0.txt`).
- Guest dylibs and fonts ship their own licenses under `LICENSES/`.
