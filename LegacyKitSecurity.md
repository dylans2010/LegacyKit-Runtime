# LegacyKit Security & Isolation

Every imported legacy application is treated as **untrusted executable
content**. The following controls are implemented:

## Archive handling

- `LegacyZip.listEntries` parses the ZIP central directory before any
  extraction; `validateEntryPaths` rejects absolute paths, `..` components,
  backslashes, drive letters, and NUL bytes. Extraction only proceeds after
  every entry validates (`IPAExtractor.extractAppBundle`).
- Extraction is delegated to the Zip package (minizip) after validation.
- `LegacyZip.writeArchive` emits stored entries with correct CRC-32; output
  verified with system `unzip`.

## Guest filesystem isolation

- `LegacyRuntime.load` copies the guest bundle into an isolated per-app
  data root (`<app support>/LegacyKit/GuestData/<bundle id>/`) with
  `Documents/`, `Library/`, `tmp/` layout, when `isolateGuestBundle` is set.
- `embedGuestInPlace` excludes `LegacyResources` during the staging copy to
  prevent recursive self-embedding.
- The guest never receives host filesystem paths; upstream resolves guest
  paths inside its own bundle/data directories.

## Execution isolation

- Guest pointers are 32-bit and bounds-checked by the upstream `Mem` layer
  (host `mmap` region); out-of-bounds accesses fault inside the interpreter.
- The interpreter is a plain ARM interpreter — **no JIT**, so no RWX guest
  pages and no code-injection surface beyond normal memory corruption inside
  the sandboxed address space.
- Required host entitlements are limited to
  `extended-virtual-addressing` and `increased-memory-limit`, both
  provisioning-supported.

## Credential separation

- LegacyKit exposes **no** signing infrastructure to the guest: no access to
  certificates, provisioning profiles, keys, or other apps' containers.
- `SigningHandler._prepareLegacySupport` only *adds* `LegacyResources/` and
  `LegacyConfiguration.plist` to the app being signed; it does not read or
  modify signing material.
- The compatibility host reads only `LegacyResources/OriginalApplication` and
  `LegacyConfiguration.plist` inside its own bundle.

## DRM

FairPlay-encrypted executables (`cryptid != 0`) produce
`LegacyCompatibilityStatus.unsupported` / `LegacyError.encryptedExecutable`.
LegacyKit contains no decryption code.

## Panic safety

The Rust FFI installs upstream's panic hook and routes panics to the log
callback (`legacykit_set_log_callback`) instead of crashing silently.
