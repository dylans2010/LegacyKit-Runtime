# LegacyKit Compatibility

## Architecture support

Detected from Mach-O `cputype`/`cpusubtype` (thin and fat binaries):

| Architecture | Native on modern iOS | LegacyCore emulation |
|---|---|---|
| ARMv6 | — | ✅ interpreter (mGBA-derived) |
| ARMv7 | — | ✅ interpreter |
| ARMv7s | — | ✅ interpreter |
| ARM64 | ✅ preferred | — |
| ARM64e | ✅ preferred | — |
| ARM64_32 (watchOS) | — | ❌ unsupported |
| Other (x86, ppc…) | — | ❌ unsupported |

When a universal binary contains both 32-bit and 64-bit slices, the native
slice is preferred and the app is reported `.native` — emulation is not used.

## Verdict states (`LegacyCompatibilityStatus`)

- `.native` — usable ARM64/ARM64e slice; no emulation.
- `.supported` — 32-bit ARM slice, no blocking findings.
- `.partiallySupported` — emulatable but with warnings (min-OS newer than the
  tested target, known-unsupported dependencies).
- `.unsupported` — encrypted executable, no usable slice, or blocking deps.
- `.unknown` — analysis inconclusive (unreadable/missing binaries).

## Framework coverage (upstream HLE layer)

Implemented upstream (high-level emulation, not binary compatibility):

- **Foundation / CoreFoundation** — collections, strings, dates, notification
  center, run loop, bundles.
- **UIKit** — app lifecycle, views, gestures, appearance.
- **CoreGraphics / QuartzCore** — drawing, layers, fonts (bundled fonts).
- **OpenGL ES 1.1** — translated to host GL.
- **AudioToolbox / AVFoundation (partial)** — IMA4/MP3/AAC-LC/ALAC/PCM via
  Symphonia, OpenAL output.
- **libc / libSystem** — POSIX/BSD syscall surface, pthreads, malloc zones.
- **Objective-C runtime** — legacy message dispatch, blocks, ARC-era semantics.

Known gaps are enumerated in `LKCompatibilityAnalyzer.knownUnsupportedDependencies`
(e.g. CoreBluetooth, HealthKit, PassKit-era APIs that post-date the emulator's
target era) — matched against imported dylib install names.

## Hard limits

- **FairPlay/DRM**: `cryptid != 0` ⇒ `.unsupported`. No decryption is attempted.
- **JIT-dependent apps**: the interpreter cannot execute code the guest
  generates at runtime (no RWX guest pages by design).
- **Private SPI / kernel interfaces**: not implemented.
- **iOS version skew**: apps built against APIs newer than ~iOS 7-era HLE
  surface may partially work; reported via `minimumOSVersion` findings.
- **Extensions**: app extensions embedded in the IPA are analyzed but not
  emulated; only the main executable path is executable.

## Performance expectations

Interpreter-bound. `expectedPerformance` in the report is
"Interpreter-bound; expect reduced frame rates on GPU-heavy apps" for the
emulation path. No benchmarks are fabricated; measure on-device after the
runtime core is built.
