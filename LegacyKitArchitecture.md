# LegacyKit Architecture

Investigation of the upstream runtime and the design LegacyKit adopts.

## Upstream foundation

- Repository: <https://github.com/iDared32bit-emu/iDared32bit>
- Pinned revision: `570aedfc598385b049e5ffea08425ec886472046` (vendored at
  `LegacyKit/Runtime/Upstream`, see `Runtime/VERSION`)
- Upstream is a fork of **touchHLE**, a high-level emulator (HLE) for early
  iOS applications, written in **Rust** (`crate-type = ["cdylib", "staticlib", "rlib"]`).
- License: **MPL-2.0** (permissive, file-level copyleft). Vendored dylibs carry
  GPL-family `COPYING` notices for libstdc++/libgcc (imported guest libraries,
  not linked into the host); fonts carry their own licenses. All notices are
  preserved under `LegacyKit/LICENSES/`.

## Execution architecture (upstream)

```
┌─────────────────────────────────────────────────────────────┐
│ Host process (ARM64 iOS)                                    │
│                                                             │
│  SDL2 event loop / window (vendor/SDL fork, touchhle-ios-host)│
│        │                                                    │
│        ▼                                                    │
│  Rust crate `touchHLE` (src/)                               │
│    ├─ bin.rs / lib.rs        entry: touchHLE::main(args)     │
│    ├─ cpu/                   ARM interpreter                │
│    │   └─ mgba_wrapper ──► vendor/mgba_arm (C, mGBA-derived) │
│    ├─ mem/                   guest virtual memory (host mmap)│
│    ├─ dyld/ mach_o.rs        Mach-O load, fat slice select,  │
│    │                         symbol resolution               │
│    ├─ objc/                  legacy Objective-C runtime     │
│    ├─ frameworks/            Foundation/UIKit/AVFoundation/  │
│    │                         CoreGraphics/OpenAL/etc HLE     │
│    ├─ libc/                  BSD/POSIX syscall emulation     │
│    ├─ gles/                  GLES1 → host GL translation    │
│    ├─ audio/                 IMA4 + Symphonia decode → OpenAL│
│    ├─ fs/ bundle.rs          guest filesystem isolation      │
│    └─ window.rs              SDL window/input/audio bridge   │
└─────────────────────────────────────────────────────────────┘
```

Key facts verified from source:

- **CPU**: plain interpreter built on mGBA's ARM core, extended to ARMv7-A /
  armv7s (VFPv3/v4, NEON, Thumb-2). **No JIT, no private entitlements for
  code execution, no jailbreak.** (`src/cpu.rs`, `src/cpu/mgba_wrapper/`,
  `vendor/mgba_arm/`)
- **Mach-O**: `src/mach_o.rs` + `mach_object` crate; fat-binary slice
  selection picks the best 32-bit slice automatically.
- **Memory**: guest memory is ordinary host `mmap` (`src/mem/host.rs`); guest
  pointers are 32-bit and bounds-checked through `Mem::read/write`.
- **Host requirements**: the iOS app only needs
  `com.apple.developer.kernel.extended-virtual-addressing` and
  `com.apple.developer.kernel.increased-memory-limit` — both standard
  provisioning-supported entitlements (`iphone/iDared32bit/iDared32bit.entitlements`).
- **Windowing/input**: SDL2 fork `iDared32bit-emu/rust-sdl2` branch
  `touchhle-ios-host` + `vendor/SDL` submodule (same revision required).
- **Entry point**: `SDL_main(argc, argv)` exported from the Rust staticlib;
  `touchHLE::main` takes the app path (`.app` bundle or `.ipa`) plus options.
  Upstream UI (app picker) is SwiftUI inside the `iphone/` app — **not** part of
  the reusable core.

## What is extractable

| Component | Reuse strategy |
|---|---|
| Rust core (`src/`, `vendor/mgba_arm`, `vendor/PVRTDecompress`, `vendor/stb`) | Build as `staticlib` → XCFramework via `Scripts/build-xcframework.sh` |
| SDL host layer (`vendor/SDL` submodule) | Built by the same cargo-xcode pipeline (sdl2 `bundled` feature) |
| Guest dylibs (`dylibs/`) | Shipped as LegacyKit resources |
| Fonts (`fonts/`) | Shipped as LegacyKit resources |
| App picker / SwiftUI UI (`iphone/`) | **Not reused** — replaced by LegacyKit SwiftUI views |
| Mach-O parsing for *analysis* | Re-implemented in Swift (`LegacyCore`) so analysis works without the Rust runtime |

## Architectural limitations (inherited from upstream)

- Only **32-bit ARM** guests (ARMv6/ARMv7/ARMv7s). ARM64 slices are ignored;
  LegacyKit detects them and prefers native execution.
- High-level emulation: apps relying on undocumented SPI, JIT-generated code,
  or kernel-level behavior will not work. DRM-encrypted binaries are
  unsupported (no FairPlay bypass — by design).
- Requires the two kernel entitlements above; on stock signing these are
  granted through normal provisioning profiles.
- Performance is interpreter-bound; upstream targets "playable", not full
  speed, on modern devices.

## LegacyKit layering

```
Portal (signer app)
  └─ LegacyKit (SwiftPM product)
       ├─ LegacyKit        public API façade (analyze/prepare/LegacyRuntime)
       ├─ LegacyCore       Mach-O parsing, arch detection, compatibility analysis
       ├─ LegacyPackaging  IPA inspection, safe extraction, host-IPA builder
       ├─ LegacyRuntime    lifecycle/state API → Rust core bridge
       └─ LegacyRuntimeCore (binaryTarget XCFramework, built by Scripts/)
            └─ touchHLE staticlib (Rust) + SDL2 + mGBA interpreter
```

`LegacyRuntimeCore` is an unconditional binary target: a stub XCFramework is
committed so the package always resolves. `Scripts/build-xcframework.sh`
overwrites the iOS slices in place with the real `libtouchHLE.a` builds; the
`macos-arm64` slice intentionally remains a stub (the SDL macOS backend
requires Carbon/HIToolbox, which an iOS-only package cannot link), so runtime
APIs throw `LegacyError.runtimeUnavailable` on macOS.
