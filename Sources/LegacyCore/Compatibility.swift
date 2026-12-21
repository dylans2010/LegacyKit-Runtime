import Foundation

/// High-level verdict for whether a guest application can run, natively or
/// under LegacyCore emulation.
public enum LegacyCompatibilityStatus: String, Sendable, Hashable, CaseIterable {
    /// A usable ARM64/ARM64e slice exists; run natively, no emulation needed.
    case native
    /// 32-bit ARM executable fully within LegacyCore's supported surface.
    case supported
    /// Emulatable, but with caveats (missing frameworks, high OS requirement,
    /// unusual dependencies).
    case partiallySupported
    /// Cannot run: encrypted, unsupported arch, or missing required runtime
    /// pieces with no workaround.
    case unsupported
    /// Analysis could not reach a verdict (e.g. unreadable binary).
    case unknown

    public var displayName: String {
        switch self {
        case .native: return "Native"
        case .supported: return "Supported"
        case .partiallySupported: return "Partially Supported"
        case .unsupported: return "Unsupported"
        case .unknown: return "Unknown"
        }
    }
}

/// Severity of an individual compatibility finding.
public enum LegacyFindingSeverity: String, Sendable, Hashable {
    case info
    case warning
    case error
}

/// A single structured finding produced by the analyzer.
public struct LegacyCompatibilityFinding: Sendable, Hashable {
    public let severity: LegacyFindingSeverity
    public let code: String
    public let message: String

    public init(severity: LegacyFindingSeverity, code: String, message: String) {
        self.severity = severity
        self.code = code
        self.message = message
    }
}

/// Aggregated analysis of one Mach-O executable.
public struct LegacyExecutableAnalysis: Sendable {
    /// Path of the executable relative to the app bundle root.
    public let path: String
    /// All architectures found across slices.
    public let architectures: [LKGArchitecture]
    /// The slice LegacyKit would select for execution, if any.
    public let selectedArchitecture: LKGArchitecture?
    /// Whether any slice is FairPlay-encrypted.
    public let isEncrypted: Bool
    /// Minimum OS version declared by the selected slice.
    public let minimumOSVersion: OperatingSystemVersion?
    /// Dynamic libraries the executable imports.
    public let importedLibraries: [String]
    /// Count of undefined symbols (imports).
    public let importedSymbolCount: Int
    /// Whether the binary is a dylib/framework rather than the main executable.
    public let isDynamicLibrary: Bool

    public init(
        path: String,
        architectures: [LKGArchitecture],
        selectedArchitecture: LKGArchitecture?,
        isEncrypted: Bool,
        minimumOSVersion: OperatingSystemVersion?,
        importedLibraries: [String],
        importedSymbolCount: Int,
        isDynamicLibrary: Bool
    ) {
        self.path = path
        self.architectures = architectures
        self.selectedArchitecture = selectedArchitecture
        self.isEncrypted = isEncrypted
        self.minimumOSVersion = minimumOSVersion
        self.importedLibraries = importedLibraries
        self.importedSymbolCount = importedSymbolCount
        self.isDynamicLibrary = isDynamicLibrary
    }
}

/// Full compatibility report for an IPA or .app bundle.
public struct LegacyCompatibilityReport: Sendable {
    public let status: LegacyCompatibilityStatus
    /// Analysis per discovered Mach-O executable.
    public let executables: [LegacyExecutableAnalysis]
    /// Whether a native ARM64 slice exists anywhere relevant.
    public let hasNativeSlice: Bool
    /// Whether an emulatable 32-bit slice exists.
    public let hasEmulatableSlice: Bool
    /// Frameworks required by the main executable.
    public let requiredFrameworks: [String]
    /// Dependencies known to be unsupported by the emulator.
    public let unsupportedDependencies: [String]
    /// Human-readable findings, ordered by severity.
    public let findings: [LegacyCompatibilityFinding]
    /// Rough performance expectation for the emulation path.
    public let expectedPerformance: String

    public init(
        status: LegacyCompatibilityStatus,
        executables: [LegacyExecutableAnalysis],
        hasNativeSlice: Bool,
        hasEmulatableSlice: Bool,
        requiredFrameworks: [String],
        unsupportedDependencies: [String],
        findings: [LegacyCompatibilityFinding],
        expectedPerformance: String
    ) {
        self.status = status
        self.executables = executables
        self.hasNativeSlice = hasNativeSlice
        self.hasEmulatableSlice = hasEmulatableSlice
        self.requiredFrameworks = requiredFrameworks
        self.unsupportedDependencies = unsupportedDependencies
        self.findings = findings
        self.expectedPerformance = expectedPerformance
    }
}

/// Analyzes Mach-O executables inside an app bundle / IPA payload and
/// produces a structured compatibility verdict.
public struct LKCompatibilityAnalyzer: Sendable {

    /// Dependencies the upstream emulator does not implement. Matched against
    /// install names of imported libraries.
    public static let knownUnsupportedDependencies: [String] = [
        "/System/Library/Frameworks/CoreBluetooth.framework/CoreBluetooth",
        "/System/Library/Frameworks/CoreNFC.framework/CoreNFC",
        "/System/Library/Frameworks/ExternalAccessory.framework/ExternalAccessory",
        "/System/Library/Frameworks/HealthKit.framework/HealthKit",
        "/System/Library/Frameworks/HomeKit.framework/HomeKit",
        "/System/Library/Frameworks/PassKit.framework/PassKit",
        "/System/Library/Frameworks/Social.framework/Social",
        "/System/Library/Frameworks/Twitter.framework/Twitter",
        "/System/Library/Frameworks/MessageUI.framework/MessageUI",
        "/usr/lib/libSystem.B.dylib" // never matched literally; placeholder guard
    ]

    /// Minimum iOS version the emulator can reasonably target. Apps requiring
    /// APIs newer than what the HLE layer implements may misbehave.
    public var maximumSupportedMinOS: OperatingSystemVersion = .init(
        majorVersion: 7, minorVersion: 1, patchVersion: 0
    )

    public init() {}

    /// Analyze every Mach-O executable found under `appBundleURL`.
    /// `appBundleURL` must point at the `.app` bundle root (the directory that
    /// contains Info.plist and the main executable).
    public func analyzeAppBundle(at appBundleURL: URL) throws -> LegacyCompatibilityReport {
        var executables: [URL] = []
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: appBundleURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw LegacyError.underlying("cannot enumerate app bundle")
        }

        // Determine the main executable name from Info.plist.
        var mainExecutableName: String?
        if let plist = NSDictionary(contentsOf:
            appBundleURL.appendingPathComponent("Info.plist")) {
            mainExecutableName = plist["CFBundleExecutable"] as? String
        }

        for case let url as URL in enumerator {
            guard isMachOFile(url) else { continue }
            // Skip resources that aren't loadable code: .nib, .car, etc. won't
            // parse anyway; the Mach-O magic check already filters.
            executables.append(url)
        }

        // Sort so the main executable is analyzed first.
        executables.sort { lhs, rhs in
            let lMain = lhs.lastPathComponent == mainExecutableName
            let rMain = rhs.lastPathComponent == mainExecutableName
            if lMain != rMain { return lMain }
            return lhs.path < rhs.path
        }

        var analyses: [LegacyExecutableAnalysis] = []
        var findings: [LegacyCompatibilityFinding] = []
        var sawEncrypted = false
        var sawEmulatable = false
        var sawNative = false
        var requiredFrameworks = Set<String>()
        var unsupportedDeps = Set<String>()

        for url in executables {
            let rel = url.path.replacingOccurrences(
                of: appBundleURL.path + "/", with: ""
            )
            do {
                let macho = try MachOParser.parse(url: url)
                guard let slice = macho.preferredSlice else {
                    findings.append(.init(
                        severity: .warning, code: "no-usable-slice",
                        message: "\(rel): no ARM slice usable by LegacyKit"
                    ))
                    continue
                }

                let isMain = url.lastPathComponent == mainExecutableName
                if slice.isEncrypted {
                    sawEncrypted = true
                    findings.append(.init(
                        severity: .error, code: "encrypted",
                        message: "\(rel): FairPlay-encrypted executable cannot be emulated"
                    ))
                }
                if slice.architecture.isEmulatable { sawEmulatable = true }
                if slice.architecture.isNative { sawNative = true }

                // Collect framework dependencies of the main executable (and
                // embedded frameworks get their own pass).
                if isMain {
                    for lib in slice.importedLibraries {
                        if lib.contains(".framework/") {
                            requiredFrameworks.insert(lib)
                        }
                        for bad in Self.knownUnsupportedDependencies
                        where bad != "/usr/lib/libSystem.B.dylib" && lib.hasSuffix(bad) {
                            unsupportedDeps.insert(lib)
                        }
                    }
                    if let minOS = slice.minimumOSVersion,
                       compare(minOS, to: maximumSupportedMinOS) > 0 {
                        findings.append(.init(
                            severity: .warning, code: "min-os",
                            message: "\(rel): requires iOS \(minOS.majorVersion).\(minOS.minorVersion).\(minOS.patchVersion) — newer than the emulator's tested target"
                        ))
                    }
                }

                analyses.append(LegacyExecutableAnalysis(
                    path: rel,
                    architectures: macho.architectures,
                    selectedArchitecture: slice.architecture,
                    isEncrypted: slice.isEncrypted,
                    minimumOSVersion: slice.minimumOSVersion,
                    importedLibraries: slice.importedLibraries,
                    importedSymbolCount: slice.importedSymbols.count,
                    isDynamicLibrary: slice.isDynamicLibrary
                ))
            } catch let error as LegacyError {
                findings.append(.init(
                    severity: .warning, code: "parse-failed",
                    message: "\(rel): \(error.description)"
                ))
            } catch {
                findings.append(.init(
                    severity: .warning, code: "parse-failed",
                    message: "\(rel): \(error.localizedDescription)"
                ))
            }
        }

        let status: LegacyCompatibilityStatus
        if sawEncrypted {
            status = .unsupported
        } else if sawNative && !sawEmulatable {
            status = .native
        } else if sawEmulatable {
            let hasBlockingDeps = !unsupportedDeps.isEmpty
            let hasWarnings = findings.contains { $0.severity == .warning }
            status = hasBlockingDeps ? .partiallySupported
                : (hasWarnings ? .partiallySupported : .supported)
        } else if analyses.isEmpty {
            status = .unknown
        } else {
            status = .unsupported
        }

        return LegacyCompatibilityReport(
            status: status,
            executables: analyses,
            hasNativeSlice: sawNative,
            hasEmulatableSlice: sawEmulatable,
            requiredFrameworks: requiredFrameworks.sorted(),
            unsupportedDependencies: unsupportedDeps.sorted(),
            findings: findings.sorted { lhs, rhs in
                let order: [LegacyFindingSeverity] = [.error, .warning, .info]
                return (order.firstIndex(of: lhs.severity) ?? 2)
                     < (order.firstIndex(of: rhs.severity) ?? 2)
            },
            expectedPerformance: sawEmulatable
                ? "Interpreter-bound; expect reduced frame rates on GPU-heavy apps"
                : "Native execution"
        )
    }

    /// Analyze a single Mach-O file.
    public func analyzeMachO(at url: URL) throws -> MachOFile {
        try MachOParser.parse(url: url)
    }

    private func isMachOFile(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 4), head.count == 4 else { return false }
        let magics: [UInt32] = [0xfeedface, 0xfeedfacf, 0xcefaedfe, 0xcffaedfe]
        let fat: [UInt32] = [0xcafebabe, 0xcafebabf]
        let raw = head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
        let be = raw.bigEndian
        return magics.contains(raw) || fat.contains(be)
    }

    private func compare(_ lhs: OperatingSystemVersion, to rhs: OperatingSystemVersion) -> Int {
        if lhs.majorVersion != rhs.majorVersion { return lhs.majorVersion - rhs.majorVersion }
        if lhs.minorVersion != rhs.minorVersion { return lhs.minorVersion - rhs.minorVersion }
        return lhs.patchVersion - rhs.patchVersion
    }
}
