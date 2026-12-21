# LegacyKit Integration

How LegacyKit is wired into the Portal signer.

## Package integration

`Portal.xcodeproj` references `LegacyKit` as an
`XCLocalSwiftPackageReference` (relativePath `LegacyKit`) and links
the `LegacyKit` product into the Portal target's Frameworks phase. The
package manifest always includes the `LegacyRuntimeCore` binary target; Portal
builds with the stub XCFramework so the app stays small. The real runtime is
built with `Scripts/build-xcframework.sh` and published to the
LegacyKit-Runtime repository. Runtime assets (dylibs, fonts, compatibility
host) are not bundled with the app: enabling **Legacy App Support** shows an
"Installing Assets..." state and downloads `LegacyKitRuntime.zip` through
`LegacyRuntimeInstaller` into `<Application Support>/LegacyKit/Runtime`.

## Signing pipeline

```
User imports IPA ──► app extracted to .app bundle (existing flow)
        │
        ▼
SigningView ── options.legacyAppSupport == true?
        │   └─ shows "Legacy Compatibility" link (LegacyCompatibilityView)
        ▼
SigningHandler.modify()
        │
        ├─ _locateMachosAndFixupArm64eSlice (existing)
        ├─ _prepareLegacySupport (NEW, LegacyKit)
        │     ├─ LKCompatibilityAnalyzer.analyzeAppBundle
        │     ├─ native-only apps → pass through untouched
        │     ├─ encrypted/unsupported → signing aborted with reason
        │     └─ emulatable → embedGuestInPlace() writes
        │           LegacyResources/OriginalApplication + LegacyConfiguration.plist
        ▼
ZsignHandler.disinject()/sign()  (unchanged)
```

Key properties:

- **Non-disruptive**: when `legacyAppSupport` is off (default), the signing
  path is byte-for-byte identical to before.
- **Fail-closed**: encrypted (FairPlay) executables and unsupported
  dependencies abort signing with an explicit error rather than producing a
  broken install.
- **No entitlement copying**: LegacyKit never copies guest entitlements into
  the host; entitlements continue to come from the existing signing options.

## UI

| View | Purpose |
|---|---|
| `SigningOptionsView` → "Legacy App Support" section | `Enable Legacy App Support` toggle (hidden in per-app temporary options) |
| `LegacyCompatibilityView` | Full analysis: verdict, architectures, dependencies, findings, actions |
| `LegacyConfigurationView` | Edits `LegacyConfiguration` (memory limit, persistence, log level, auto-launch) |
| `LegacyPreparationView` | Runs prepare; standalone IPA or in-signer embedding with progress |
| `LegacyRuntimeSettingsView` | Device-persisted runtime defaults (`LegacyRuntimeSettingsStore`) |
| `LegacyRuntimeLogsView` | Live `LegacyRuntime.events` console |
| `LegacyDiagnosticsView` | Runtime/core availability + guest snapshot |
| `LegacyAppsView` | Lists apps for legacy analysis (library surface) |

## Public API used by the app

```swift
import LegacyKit

let report = try LKCompatibilityAnalyzer().analyzeAppBundle(at: appURL)
let builder = LKIPABuilder()
try builder.embedGuestInPlace(appBundleURL: appURL, configuration: config)
let runtime = LegacyRuntime()   // execution (requires real runtime core)
```

## Standalone host packages

`LKIPABuilder.build(...)` produces `Payload/<Name>.app` containing the ARM64
`CompatibilityHost` executable, `LegacyResources/OriginalApplication` (full
guest bundle), `LegacyResources/Runtime/{dylibs,fonts}`, and
`LegacyConfiguration.plist`. The host binary is produced by
`Scripts/build-host.sh`; without it, standalone packaging throws
`.runtimeUnavailable`.
