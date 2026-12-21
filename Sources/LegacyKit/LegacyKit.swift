import Foundation
@_exported import LegacyCore
@_exported import LegacyPackaging
@_exported import LegacyRuntime

/// Result of `LegacyKit.analyze(ipaAt:)`.
public struct LegacyAnalysisResult: Sendable {
    /// URL of the extracted `.app` bundle inside the IPA payload.
    public let appBundlePath: String
    /// Compatibility verdict.
    public let compatibility: LegacyCompatibilityReport
    /// Guest metadata (name, version, bundle id).
    public let guest: LegacyGuestMetadata.Info

    public init(
        appBundlePath: String,
        compatibility: LegacyCompatibilityReport,
        guest: LegacyGuestMetadata.Info
    ) {
        self.appBundlePath = appBundlePath
        self.compatibility = compatibility
        self.guest = guest
    }
}

/// Result of `LegacyKit.prepare(ipaAt:)`.
public struct LegacyPreparationResult: Sendable {
    /// The prepared IPA URL (compatibility host package) when standalone
    /// packaging was requested and a host executable was available.
    public let preparedIPA: URL?
    /// The staged host `.app` bundle, if built.
    public let hostAppBundle: URL?
    /// The extracted guest `.app` bundle used as input.
    public let guestAppBundle: URL
    /// Embedded configuration.
    public let configuration: LegacyConfiguration
    /// Compatibility report computed during preparation.
    public let compatibility: LegacyCompatibilityReport

    public init(
        preparedIPA: URL?,
        hostAppBundle: URL?,
        guestAppBundle: URL,
        configuration: LegacyConfiguration,
        compatibility: LegacyCompatibilityReport
    ) {
        self.preparedIPA = preparedIPA
        self.hostAppBundle = hostAppBundle
        self.guestAppBundle = guestAppBundle
        self.configuration = configuration
        self.compatibility = compatibility
    }
}

/// Options controlling `LegacyKit.prepare`.
public struct LegacyPreparationOptions: Sendable {
    /// When true, produce a standalone compatibility-host IPA. Requires a
    /// prebuilt host executable (see `hostExecutable`). When false, only the
    /// guest bundle is extracted and embedded resources are prepared for
    /// in-signer execution.
    public var buildStandaloneIPA: Bool
    /// Prebuilt ARM64 host executable for standalone packaging.
    public var hostExecutable: LKIPABuilder.HostExecutable?
    /// Working directory for intermediate files.
    public var workDirectory: URL?
    /// Runtime configuration embedded in the output.
    public var configuration: LegacyConfiguration

    public static let `default` = LegacyPreparationOptions()

    public init(
        buildStandaloneIPA: Bool = false,
        hostExecutable: LKIPABuilder.HostExecutable? = nil,
        workDirectory: URL? = nil,
        configuration: LegacyConfiguration = .default
    ) {
        self.buildStandaloneIPA = buildStandaloneIPA
        self.hostExecutable = hostExecutable
        self.workDirectory = workDirectory
        self.configuration = configuration
    }
}

/// Top-level façade for LegacyKit. All entry points are async and
/// cancellation-aware.
public enum LegacyKit {

    /// Analyzes an IPA: extracts the payload, locates the app bundle, parses
    /// every Mach-O executable, and returns a compatibility report.
    public static func analyze(ipaAt ipaURL: URL) async throws -> LegacyAnalysisResult {
        try await withCheckedThrowingContinuation { continuation in
            // Extraction + analysis is CPU/IO bound; hop off the caller.
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try analyzeSynchronously(ipaAt: ipaURL)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Compatibility check shortcut returning just the report.
    public static func checkCompatibility(ipaAt ipaURL: URL) async throws -> LegacyCompatibilityReport {
        try await analyze(ipaAt: ipaURL).compatibility
    }

    /// Analyzes an already-extracted `.app` bundle.
    public static func analyze(appBundleAt bundleURL: URL) async throws -> LegacyAnalysisResult {
        let analyzer = LKCompatibilityAnalyzer()
        let report = try analyzer.analyzeAppBundle(at: bundleURL)
        let guest = LegacyGuestMetadata.read(appBundleURL: bundleURL)
        return LegacyAnalysisResult(
            appBundlePath: bundleURL.path,
            compatibility: report,
            guest: guest
        )
    }

    /// Prepares a legacy IPA for execution.
    ///
    /// - `buildStandaloneIPA == false`: extracts the guest bundle and embeds
    ///   `LegacyResources/` + `LegacyConfiguration.plist` — suitable for the
    ///   signer's in-place signing flow.
    /// - `buildStandaloneIPA == true`: additionally builds a standalone
    ///   compatibility-host IPA (requires `hostExecutable`).
    public static func prepare(
        ipaAt ipaURL: URL,
        configuration: LegacyConfiguration = .default,
        options: LegacyPreparationOptions = .default
    ) async throws -> LegacyPreparationResult {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let result = try prepareSynchronously(
                        ipaAt: ipaURL, configuration: configuration, options: options
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    // MARK: - Synchronous workers

    private static func analyzeSynchronously(ipaAt ipaURL: URL) throws -> LegacyAnalysisResult {
        let fm = FileManager.default
        let workDir = fm.temporaryDirectory
            .appendingPathComponent("LegacyKit_Analyze_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        let appBundle = try IPAExtractor.extractAppBundle(from: ipaURL, to: workDir)
        let analyzer = LKCompatibilityAnalyzer()
        let report = try analyzer.analyzeAppBundle(at: appBundle)
        let guest = LegacyGuestMetadata.read(appBundleURL: appBundle)
        return LegacyAnalysisResult(
            appBundlePath: appBundle.path,
            compatibility: report,
            guest: guest
        )
    }

    private static func prepareSynchronously(
        ipaAt ipaURL: URL,
        configuration: LegacyConfiguration,
        options: LegacyPreparationOptions
    ) throws -> LegacyPreparationResult {
        let fm = FileManager.default
        let workDir = options.workDirectory ?? fm.temporaryDirectory
            .appendingPathComponent("LegacyKit_Prepare_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

        let appBundle = try IPAExtractor.extractAppBundle(from: ipaURL, to: workDir)
        let analyzer = LKCompatibilityAnalyzer()
        let report = try analyzer.analyzeAppBundle(at: appBundle)

        var preparedIPA: URL?
        var hostAppBundle: URL?

        if options.buildStandaloneIPA {
            guard let host = options.hostExecutable else {
                throw LegacyError.runtimeUnavailable
            }
            let outputIPA = workDir.appendingPathComponent("CompatibilityHost.ipa")
            let builder = LKIPABuilder()
            let result = try builder.build(
                appBundleURL: appBundle,
                host: host,
                outputURL: outputIPA,
                stagingDirectory: workDir.appendingPathComponent("HostStage", isDirectory: true),
                configuration: configuration,
                runtimeResourcesDirectory: LegacyRuntimeResources.resourcesDirectory
            )
            preparedIPA = result.ipaURL
            hostAppBundle = result.appBundleURL
        }

        return LegacyPreparationResult(
            preparedIPA: preparedIPA,
            hostAppBundle: hostAppBundle,
            guestAppBundle: appBundle,
            configuration: configuration,
            compatibility: report
        )
    }
}
