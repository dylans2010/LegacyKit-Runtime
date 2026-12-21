import Foundation

/// CPU architectures relevant to legacy iOS executables.
public enum LKGArchitecture: String, Sendable, Hashable, CaseIterable {
    case armv6
    case armv7
    case armv7s
    case arm64
    case arm64e
    case arm64_32
    case other

    /// Whether this architecture can be emulated by LegacyCore (the upstream
    /// mGBA-derived interpreter targets ARMv6/ARMv7/ARMv7s).
    public var isEmulatable: Bool {
        switch self {
        case .armv6, .armv7, .armv7s: return true
        default: return false
        }
    }

    /// Whether the architecture runs natively on modern ARM64 iOS devices.
    public var isNative: Bool {
        switch self {
        case .arm64, .arm64e: return true
        default: return false
        }
    }

    public var displayName: String { rawValue }
}

/// A single architecture slice inside a Mach-O binary (thin or fat).
public struct MachOSlice: Sendable {
    public let architecture: LKGArchitecture
    /// `cputype` / `cpusubtype` as stored in the Mach-O header.
    public let cpuType: UInt32
    public let cpuSubType: UInt32
    /// Byte offset of this slice within the containing file.
    public var offset: UInt64
    /// Byte size of this slice.
    public var size: UInt64
    /// Whether this slice is encrypted (FairPlay `cryptid != 0`).
    public var isEncrypted: Bool = false
    /// Load commands parsed for this slice.
    public var loadCommands: [MachOLoadCommand] = []
    /// Minimum OS version required, if declared.
    public var minimumOSVersion: OperatingSystemVersion?
    /// Whether the slice is a dynamic library rather than an executable.
    public var isDynamicLibrary: Bool = false
    /// Entry point file offset (`LC_MAIN`) if present.
    public var entryPointOffset: UInt64?
    /// Imported dynamic library install names.
    public var importedLibraries: [String] = []
    /// Undefined (imported) symbol names.
    public var importedSymbols: [String] = []
    /// Defined/exported symbol names (capped for memory efficiency).
    public var exportedSymbols: [String] = []

    public init(
        architecture: LKGArchitecture,
        cpuType: UInt32,
        cpuSubType: UInt32,
        offset: UInt64,
        size: UInt64
    ) {
        self.architecture = architecture
        self.cpuType = cpuType
        self.cpuSubType = cpuSubType
        self.offset = offset
        self.size = size
    }
}

/// Kind of Mach-O load command, kept generic for analysis purposes.
public enum MachOLoadCommandKind: Sendable {
    case segment32
    case segment64
    case symtab
    case dysymtab
    case dylib(String)      // install name
    case dylinker(String)
    case encryptionInfo(cryptID: UInt32)
    case versionMinOS(OperatingSystemVersion)
    case buildVersion(platform: UInt32, minOS: OperatingSystemVersion, sdk: OperatingSystemVersion)
    case entryPoint(UInt64)
    case rpath(String)
    case codeSignature
    case uuid(UUID)
    case other(UInt32)
}

public struct MachOLoadCommand: Sendable {
    public let kind: MachOLoadCommandKind
    /// File offset (within the slice) of the command.
    public let offset: UInt64

    public init(kind: MachOLoadCommandKind, offset: UInt64) {
        self.kind = kind
        self.offset = offset
    }
}

/// A parsed Mach-O file: either a thin binary or a fat/universal binary.
public struct MachOFile: Sendable {
    /// All architecture slices found, in file order.
    public let slices: [MachOSlice]
    /// Whether the file is a fat (universal) binary.
    public let isFat: Bool
    /// Total file size in bytes.
    public let fileSize: UInt64

    public init(slices: [MachOSlice], isFat: Bool, fileSize: UInt64) {
        self.slices = slices
        self.isFat = isFat
        self.fileSize = fileSize
    }

    /// The "best" slice for execution: prefer emulatable 32-bit ARM, then
    /// native ARM64. Returns nil when nothing usable exists.
    public var preferredSlice: MachOSlice? {
        slices.first { $0.architecture.isEmulatable } ?? slices.first { $0.architecture.isNative }
    }

    /// Every distinct architecture present.
    public var architectures: [LKGArchitecture] {
        var seen = Set<LKGArchitecture>()
        return slices.map(\.architecture).filter { seen.insert($0).inserted }
    }
}
