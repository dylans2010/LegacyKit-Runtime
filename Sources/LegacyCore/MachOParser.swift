import Foundation

/// Parses Mach-O binaries (thin and fat/universal) for architecture
/// detection, load-command analysis, encryption status, and imports.
///
/// This is an analysis-only parser: it never executes or modifies guest code.
public enum MachOParser {

    // MARK: - Mach-O constants

    private static let MH_MAGIC: UInt32 = 0xfeedface      // 32-bit
    private static let MH_MAGIC_64: UInt32 = 0xfeedfacf
    private static let MH_CIGAM: UInt32 = 0xcefaedfe      // byte-swapped 32
    private static let MH_CIGAM_64: UInt32 = 0xcffaedfe    // byte-swapped 64
    private static let FAT_MAGIC: UInt32 = 0xcafebabe      // big-endian on disk
    private static let FAT_MAGIC_64: UInt32 = 0xcafebabf

    private static let CPU_TYPE_ARM: UInt32 = 12
    private static let CPU_TYPE_ARM64: UInt32 = 0x0100_000C
    private static let CPU_TYPE_ARM64_32: UInt32 = 0x0200_000C

    private static let CPU_SUBTYPE_MASK: UInt32 = 0x00ff_ffff
    private static let CPU_SUBTYPE_ARM_V6: UInt32 = 6
    private static let CPU_SUBTYPE_ARM_V7: UInt32 = 9
    private static let CPU_SUBTYPE_ARM_V7S: UInt32 = 11
    private static let CPU_SUBTYPE_ARM64E: UInt32 = 2

    private static let LC_REQ_DYLD: UInt32 = 0x8000_0000

    // Load commands
    private static let LC_SEGMENT: UInt32 = 0x1
    private static let LC_SYMTAB: UInt32 = 0x2
    private static let LC_DYSYMTAB: UInt32 = 0xb
    private static let LC_LOAD_DYLIB: UInt32 = 0xc
    private static let LC_ID_DYLIB: UInt32 = 0xd
    private static let LC_LOAD_DYLINKER: UInt32 = 0xe
    private static let LC_LOAD_WEAK_DYLIB: UInt32 = 0x18 | LC_REQ_DYLD
    private static let LC_SEGMENT_64: UInt32 = 0x19
    private static let LC_UUID: UInt32 = 0x1b
    private static let LC_RPATH: UInt32 = 0x1c | LC_REQ_DYLD
    private static let LC_REEXPORT_DYLIB: UInt32 = 0x1f | LC_REQ_DYLD
    private static let LC_LAZY_LOAD_DYLIB: UInt32 = 0x20
    private static let LC_ENCRYPTION_INFO: UInt32 = 0x21
    private static let LC_DYLD_INFO: UInt32 = 0x22
    private static let LC_LOAD_UPWARD_DYLIB: UInt32 = 0x23 | LC_REQ_DYLD
    private static let LC_VERSION_MIN_MACOSX: UInt32 = 0x24
    private static let LC_VERSION_MIN_IPHONEOS: UInt32 = 0x25
    private static let LC_FUNCTION_STARTS: UInt32 = 0x26
    private static let LC_MAIN: UInt32 = 0x28 | LC_REQ_DYLD
    private static let LC_ENCRYPTION_INFO_64: UInt32 = 0x2c
    private static let LC_VERSION_MIN_TVOS: UInt32 = 0x2f
    private static let LC_VERSION_MIN_WATCHOS: UInt32 = 0x30
    private static let LC_BUILD_VERSION: UInt32 = 0x32
    private static let LC_CODE_SIGNATURE: UInt32 = 0x1d

    // MARK: - Public API

    /// Parse a Mach-O file from disk.
    public static func parse(url: URL) throws -> MachOFile {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try parse(data: data)
    }

    /// Parse a Mach-O file from memory.
    public static func parse(data: Data) throws -> MachOFile {
        guard data.count >= 4 else {
            throw LegacyError.malformedMachO("file too small")
        }
        let magicBE = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian }
        switch magicBE {
        case FAT_MAGIC:
            return try parseFat(data: data, is64: false)
        case FAT_MAGIC_64:
            return try parseFat(data: data, is64: true)
        default:
            return try parseThin(data: data)
        }
    }

    // MARK: - Fat binaries

    private static func parseFat(data: Data, is64: Bool) throws -> MachOFile {
        var reader = ByteReader(data: data, littleEndian: false)
        _ = try reader.readUInt32() // magic
        let nfatArch = try reader.readUInt32()
        guard nfatArch > 0, nfatArch < 64 else {
            throw LegacyError.malformedMachO("implausible nfat_arch \(nfatArch)")
        }

        var slices: [MachOSlice] = []
        for _ in 0..<nfatArch {
            let cpuType = try reader.readUInt32()
            let cpuSubType = try reader.readUInt32()
            let offset: UInt64
            let size: UInt64
            if is64 {
                offset = try reader.readUInt64()
                size = try reader.readUInt64()
                _ = try reader.readUInt32() // align
                _ = try reader.readUInt32() // reserved
            } else {
                offset = UInt64(try reader.readUInt32())
                size = UInt64(try reader.readUInt32())
                _ = try reader.readUInt32() // align
            }

            guard offset + size <= UInt64(data.count), offset < UInt64(data.count),
                  size > 0 else {
                throw LegacyError.malformedMachO("fat slice out of bounds")
            }
            let sliceData = data.subdata(in: Int(offset)..<Int(offset + size))
            var parsed = try parseThin(data: sliceData, fileData: sliceData)
            guard var slice = parsed.slices.first else {
                throw LegacyError.malformedMachO("empty fat slice")
            }
            slice.offset = offset
            slice.size = size
            // Prefer the fat arch record's cpu type if they disagree.
            if slice.cpuType != cpuType {
                slice = MachOSlice(
                    architecture: architecture(forCPUType: cpuType, cpuSubType: cpuSubType),
                    cpuType: cpuType,
                    cpuSubType: cpuSubType,
                    offset: offset,
                    size: size
                )
                slice.isEncrypted = parsed.slices[0].isEncrypted
                slice.loadCommands = parsed.slices[0].loadCommands
                slice.minimumOSVersion = parsed.slices[0].minimumOSVersion
                slice.isDynamicLibrary = parsed.slices[0].isDynamicLibrary
                slice.entryPointOffset = parsed.slices[0].entryPointOffset
                slice.importedLibraries = parsed.slices[0].importedLibraries
                slice.importedSymbols = parsed.slices[0].importedSymbols
                slice.exportedSymbols = parsed.slices[0].exportedSymbols
            }
            slices.append(slice)
        }
        return MachOFile(slices: slices, isFat: true, fileSize: UInt64(data.count))
    }

    // MARK: - Thin binaries

    /// - Parameters:
    ///   - data: bytes of the thin Mach-O image (a slice of a fat file, or the
    ///     whole file for thin binaries).
    ///   - fileData: the same bytes, kept for load-command payloads whose
    ///     offsets (symtab, etc.) are relative to the start of this image.
    private static func parseThin(data: Data, fileData: Data? = nil) throws -> MachOFile {
        guard data.count >= 28 else {
            throw LegacyError.malformedMachO("header too small")
        }
        let payload = fileData ?? data
        let firstWord = data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let (is64, swapped): (Bool, Bool)
        switch firstWord {
        case MH_MAGIC: (is64, swapped) = (false, false)
        case MH_MAGIC_64: (is64, swapped) = (true, false)
        case MH_CIGAM: (is64, swapped) = (false, true)
        case MH_CIGAM_64: (is64, swapped) = (true, true)
        default:
            throw LegacyError.malformedMachO("bad magic 0x\(String(firstWord, radix: 16))")
        }

        var reader = ByteReader(data: data, littleEndian: !swapped)
        _ = try reader.readUInt32() // magic
        let cpuType = try reader.readUInt32()
        let cpuSubType = try reader.readUInt32()
        _ = try reader.readUInt32() // filetype
        let ncmds = try reader.readUInt32()
        _ = try reader.readUInt32() // sizeofcmds
        _ = try reader.readUInt32() // flags
        if is64 { _ = try reader.readUInt32() } // reserved

        var slice = MachOSlice(
            architecture: architecture(forCPUType: cpuType, cpuSubType: cpuSubType),
            cpuType: cpuType,
            cpuSubType: cpuSubType,
            offset: 0,
            size: UInt64(data.count)
        )

        guard ncmds < 4096 else {
            throw LegacyError.malformedMachO("implausible ncmds \(ncmds)")
        }

        for _ in 0..<ncmds {
            let cmdOffset = reader.offset
            let cmd = try reader.readUInt32()
            let cmdsize = try reader.readUInt32()
            guard cmdsize >= 8, cmdsize % 4 == 0, Int(cmdsize) <= reader.remaining + 8 else {
                throw LegacyError.malformedMachO("bad cmdsize \(cmdsize) for cmd 0x\(String(cmd, radix: 16))")
            }
            let payloadBytes = try reader.readBytes(Int(cmdsize) - 8)
            var sub = ByteReader(data: payloadBytes, littleEndian: !swapped)

            let kind = try interpretLoadCommand(
                cmd: cmd, sub: &sub, is64: is64,
                slice: &slice, fileData: payload
            )
            slice.loadCommands.append(MachOLoadCommand(kind: kind, offset: UInt64(cmdOffset)))
        }

        return MachOFile(slices: [slice], isFat: false, fileSize: UInt64(data.count))
    }

    // MARK: - Load command interpretation

    private static func interpretLoadCommand(
        cmd: UInt32,
        sub: inout ByteReader,
        is64: Bool,
        slice: inout MachOSlice,
        fileData: Data
    ) throws -> MachOLoadCommandKind {
        switch cmd {
        case LC_SEGMENT, LC_SEGMENT_64:
            return is64 ? .segment64 : .segment32
        case LC_SYMTAB:
            try parseSymtab(sub: &sub, fileData: fileData, slice: &slice)
            return .other(cmd)
        case LC_DYSYMTAB:
            return .dysymtab
        case LC_LOAD_DYLIB, LC_LOAD_WEAK_DYLIB, LC_REEXPORT_DYLIB,
             LC_LAZY_LOAD_DYLIB, LC_LOAD_UPWARD_DYLIB:
            let name = try parseDylibCommand(sub: &sub)
            if !slice.importedLibraries.contains(name) {
                slice.importedLibraries.append(name)
            }
            return .dylib(name)
        case LC_ID_DYLIB:
            slice.isDynamicLibrary = true
            return .dylib(try parseDylibCommand(sub: &sub))
        case LC_LOAD_DYLINKER:
            return .dylinker(try parseDylibCommand(sub: &sub))
        case LC_UUID:
            let bytes = try sub.readBytes(16)
            return .uuid(UUID(uuid: (
                bytes[0], bytes[1], bytes[2], bytes[3],
                bytes[4], bytes[5], bytes[6], bytes[7],
                bytes[8], bytes[9], bytes[10], bytes[11],
                bytes[12], bytes[13], bytes[14], bytes[15]
            )))
        case LC_ENCRYPTION_INFO:
            _ = try sub.readUInt32() // cryptoff
            _ = try sub.readUInt32() // cryptsize
            let cryptID = try sub.readUInt32()
            slice.isEncrypted = cryptID != 0
            return .encryptionInfo(cryptID: cryptID)
        case LC_ENCRYPTION_INFO_64:
            // encryption_info_command_64: cryptoff, cryptsize, cryptid, pad
            // — all uint32 fields (16-byte payload).
            _ = try sub.readUInt32() // cryptoff
            _ = try sub.readUInt32() // cryptsize
            let cryptID = try sub.readUInt32()
            slice.isEncrypted = cryptID != 0
            return .encryptionInfo(cryptID: cryptID)
        case LC_VERSION_MIN_MACOSX, LC_VERSION_MIN_IPHONEOS,
             LC_VERSION_MIN_TVOS, LC_VERSION_MIN_WATCHOS:
            let raw = try sub.readUInt32()
            _ = try sub.readUInt32() // sdk version
            let version = decodeVersion(raw)
            slice.minimumOSVersion = version
            return .versionMinOS(version)
        case LC_BUILD_VERSION:
            let platform = try sub.readUInt32()
            let minos = decodeVersion(try sub.readUInt32())
            let sdk = decodeVersion(try sub.readUInt32())
            _ = try sub.readUInt32() // ntools
            slice.minimumOSVersion = minos
            return .buildVersion(platform: platform, minOS: minos, sdk: sdk)
        case LC_MAIN:
            let entryoff = try sub.readUInt64()
            _ = try sub.readUInt64() // stacksize
            slice.entryPointOffset = entryoff
            return .entryPoint(entryoff)
        case LC_RPATH:
            return .rpath(try parseDylibCommand(sub: &sub))
        case LC_CODE_SIGNATURE:
            return .codeSignature
        default:
            return .other(cmd)
        }
    }

    private static func decodeVersion(_ raw: UInt32) -> OperatingSystemVersion {
        OperatingSystemVersion(
            majorVersion: Int(raw >> 16),
            minorVersion: Int((raw >> 8) & 0xff),
            patchVersion: Int(raw & 0xff)
        )
    }

    /// Parses an `lc_str`-bearing command payload (dylib_command, rpath_command).
    /// The reader is positioned at the start of the payload (after cmd/cmdsize).
    private static func parseDylibCommand(sub: inout ByteReader) throws -> String {
        let nameOffset = Int(try sub.readUInt32()) // lc_str offset, from cmd start
        // Skip remaining fixed fields: timestamp, current_version,
        // compatibility_version (dylib_command) — rpath_command has only the
        // offset + path, so we handle both by seeking relative to cmd start.
        // cmd start = payload start - 8. String payload offset = nameOffset - 8.
        let stringPayloadOffset = nameOffset - 8
        let current = sub.offset
        if stringPayloadOffset > current {
            _ = try sub.readBytes(stringPayloadOffset - current)
        } else if stringPayloadOffset < current {
            // Rewind not supported; fall back to reading from current position.
        }
        let rest = try sub.readBytes(sub.remaining)
        if let end = rest.firstIndex(of: 0) {
            return String(decoding: rest[..<end], as: UTF8.self)
        }
        return String(decoding: rest, as: UTF8.self)
    }

    // MARK: - Symbol table

    private static func parseSymtab(
        sub: inout ByteReader,
        fileData: Data,
        slice: inout MachOSlice
    ) throws {
        // symtab_command payload: symoff, nsyms, stroff, strsize.
        // Offsets are relative to the start of the Mach-O image (fileData).
        let symoff = Int(try sub.readUInt32())
        let nsyms = Int(try sub.readUInt32())
        let stroff = Int(try sub.readUInt32())
        let strsize = Int(try sub.readUInt32())

        guard nsyms > 0, nsyms < 1_000_000, strsize > 0, strsize < 64 * 1024 * 1024 else { return }

        let is64 = slice.cpuType == CPU_TYPE_ARM64 || slice.cpuType == CPU_TYPE_ARM64_32
        let nlistSize = is64 ? 16 : 12
        guard symoff >= 0, stroff >= 0,
              symoff + nsyms * nlistSize <= fileData.count,
              stroff + strsize <= fileData.count else { return }

        var imported: [String] = []
        var exported: [String] = []
        let nTypeMask: UInt8 = 0x0e
        let nUndf: UInt8 = 0x0

        for i in 0..<nsyms {
            let entryOffset = symoff + i * nlistSize
            guard entryOffset + nlistSize <= fileData.count else { break }
            let nStrx = fileData.withUnsafeBytes { ptr -> UInt32 in
                ptr.baseAddress!.advanced(by: entryOffset).loadUnaligned(as: UInt32.self)
            }
            let nType = fileData[entryOffset + 4]
            guard nStrx != 0, Int(nStrx) < strsize else { continue }
            let strStart = stroff + Int(nStrx)
            guard strStart < fileData.count else { continue }
            let end = fileData[strStart...].firstIndex(of: 0) ?? fileData.count
            let name = String(decoding: fileData[strStart..<end], as: UTF8.self)
            guard !name.isEmpty else { continue }

            if nType & nTypeMask == nUndf {
                if !imported.contains(name) { imported.append(name) }
            } else if exported.count < 4096, !exported.contains(name) {
                exported.append(name)
            }
        }

        slice.importedSymbols = imported
        slice.exportedSymbols = exported
    }

    // MARK: - Architecture mapping

    /// Maps Mach-O cpu type/subtype to a LegacyKit architecture.
    public static func architecture(forCPUType cpuType: UInt32, cpuSubType: UInt32) -> LKGArchitecture {
        let subtype = cpuSubType & CPU_SUBTYPE_MASK
        switch cpuType {
        case CPU_TYPE_ARM:
            switch subtype {
            case CPU_SUBTYPE_ARM_V6: return .armv6
            case CPU_SUBTYPE_ARM_V7: return .armv7
            case CPU_SUBTYPE_ARM_V7S: return .armv7s
            default: return .other
            }
        case CPU_TYPE_ARM64:
            return subtype == CPU_SUBTYPE_ARM64E ? .arm64e : .arm64
        case CPU_TYPE_ARM64_32:
            return .arm64_32
        default:
            return .other
        }
    }
}

// MARK: - ByteReader

/// Bounds-checked little/big-endian reader over a `Data` slice.
struct ByteReader {
    let data: Data
    let littleEndian: Bool
    private(set) var offset: Int

    init(data: Data, littleEndian: Bool) {
        self.data = data
        self.littleEndian = littleEndian
        self.offset = 0
    }

    var remaining: Int { data.count - offset }

    mutating func readBytes(_ count: Int) throws -> Data {
        guard count >= 0, offset + count <= data.count else {
            throw LegacyError.malformedMachO("unexpected end of data")
        }
        let slice = data.subdata(in: offset..<(offset + count))
        offset += count
        return slice
    }

    mutating func readUInt32() throws -> UInt32 {
        let bytes = try readBytes(4)
        return bytes.withUnsafeBytes { ptr in
            let v = ptr.loadUnaligned(as: UInt32.self)
            return littleEndian ? v.littleEndian : v.bigEndian
        }
    }

    mutating func readUInt64() throws -> UInt64 {
        let bytes = try readBytes(8)
        return bytes.withUnsafeBytes { ptr in
            let v = ptr.loadUnaligned(as: UInt64.self)
            return littleEndian ? v.littleEndian : v.bigEndian
        }
    }
}
