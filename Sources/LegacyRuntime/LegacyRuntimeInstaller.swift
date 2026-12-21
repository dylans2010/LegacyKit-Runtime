import CryptoKit
import Foundation
import LegacyPackaging
import Zip

/// Downloads and installs the LegacyKit runtime assets on demand.
///
/// Portal does not bundle the runtime (dylibs, fonts and the compatibility
/// host) so the app stays small. When the user enables Legacy App Support,
/// this installer fetches `LegacyKitRuntime.zip` from the LegacyKit-Runtime
/// repository and unpacks it into `<Application Support>/LegacyKit/Runtime`.
public enum LegacyRuntimeInstaller {

    /// Version of the runtime assets published in LegacyKit-Runtime.
    public static let runtimeVersion = "1.0.0"

    /// Download location of the runtime assets archive.
    public static let downloadURL = URL(
        string: "https://raw.githubusercontent.com/dylans2010/LegacyKit-Runtime/main/Runtime/LegacyKitRuntime.zip"
    )!

    /// Expected SHA-256 of the `LegacyKitRuntime.zip` archive for `runtimeVersion`.
    /// The installer refuses archives that do not match this hash.
    public static let expectedArchiveSHA256 = "d36a255fe04936b9892b4120374129f29e432716270c3ac817a3ee3e172ee049"

    public enum InstallError: LocalizedError {
        case downloadFailed(Int)
        case checksumMismatch(expected: String, actual: String)
        case invalidArchive(String)
        case notInstalled

        public var errorDescription: String? {
            switch self {
            case .downloadFailed(let status):
                return "Could not download LegacyKit assets (HTTP \(status))."
            case .checksumMismatch(let expected, let actual):
                return "The LegacyKit assets download is corrupt (SHA-256 \(actual.prefix(12))…, expected \(expected.prefix(12))…)."
            case .invalidArchive(let reason):
                return "The LegacyKit assets archive is invalid: \(reason)"
            case .notInstalled:
                return "LegacyKit assets are not installed."
            }
        }
    }

    private static let versionMarkerName = ".runtime-version"

    /// Directory that holds the installed runtime assets.
    public static var installDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("LegacyKit/Runtime", isDirectory: true)
    }

    /// True when the expected runtime assets are installed, complete and match
    /// the runtime version this build expects.
    public static var isInstalled: Bool {
        let directory = installDirectory
        guard let version = try? String(
            contentsOf: directory.appendingPathComponent(versionMarkerName),
            encoding: .utf8
        ), version.trimmingCharacters(in: .whitespacesAndNewlines) == runtimeVersion else {
            return false
        }
        return validateInstalledLayout(at: directory)
    }

    /// Checks that every file needed to prepare a legacy app is present.
    private static func validateInstalledLayout(at directory: URL) -> Bool {
        let fm = FileManager.default
        let host = directory.appendingPathComponent("host/CompatibilityHost.gz")
        let fonts = directory.appendingPathComponent("fonts/fonts")
        let dylibs = directory.appendingPathComponent("dylibs/dylibs")
        guard fm.fileExists(atPath: host.path),
              fm.fileExists(atPath: fonts.path),
              fm.fileExists(atPath: dylibs.path),
              let hostAttributes = try? fm.attributesOfItem(atPath: host.path),
              let hostSize = hostAttributes[.size] as? NSNumber,
              hostSize.intValue >= 5_000_000,
              let hostHandle = try? FileHandle(forReadingFrom: host),
              let magic = try? hostHandle.read(upToCount: 2),
              magic == Data([0x1f, 0x8b]) else {
            return false
        }
        try? hostHandle.close()
        let requiredFont = fonts.appendingPathComponent("NotoSansJP-Regular.otf")
        let requiredDylib = dylibs.appendingPathComponent("libstdc++.6.0.9.dylib")
        return fm.fileExists(atPath: requiredFont.path)
            && fm.fileExists(atPath: requiredDylib.path)
    }

    /// SHA-256 of a file as lowercase hex.
    public static func sha256Hex(of url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Downloads and installs the runtime assets when they are missing.
    public static func installIfNeeded(
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        if isInstalled {
            progress?(1.0)
            return
        }

        progress?(0.05)
        let (archiveURL, response) = try await URLSession.shared.download(from: downloadURL)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw InstallError.downloadFailed(http.statusCode)
        }
        progress?(0.55)
        // URLSession gives a temporary file without a `.zip` extension. The Zip
        // package rejects unknown extensions, so move it to a `.zip` path first.
        let fm = FileManager.default
        let staged = fm.temporaryDirectory
            .appendingPathComponent("LegacyKitDownload_\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: staged) }
        if fm.fileExists(atPath: staged.path) {
            try fm.removeItem(at: staged)
        }
        try fm.moveItem(at: archiveURL, to: staged)
        let actualHash = try sha256Hex(of: staged)
        if actualHash != expectedArchiveSHA256 {
            throw InstallError.checksumMismatch(
                expected: expectedArchiveSHA256,
                actual: actualHash
            )
        }
        try install(fromArchiveAt: staged, progress: progress)
    }

    /// Installs runtime assets from a local zip archive.
    public static func install(
        fromArchiveAt archiveURL: URL,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory
            .appendingPathComponent("LegacyKitRuntime_\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: staging) }
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)

        do {
            let entries = try LegacyZip.listEntries(at: archiveURL)
            try LegacyZip.validateEntryPaths(entries)
        } catch {
            throw InstallError.invalidArchive(error.localizedDescription)
        }

        // The Zip package only accepts `.zip`/`.cbz` paths. Copy the archive
        // to a `.zip` path when it has another name or no extension.
        var zipURL = archiveURL
        var copiedArchive: URL?
        if archiveURL.pathExtension.lowercased() != "zip" {
            let copy = staging.deletingLastPathComponent()
                .appendingPathComponent("LegacyKitArchive_\(UUID().uuidString).zip")
            try fm.copyItem(at: archiveURL, to: copy)
            copiedArchive = copy
            zipURL = copy
        }
        defer { if let copiedArchive { try? fm.removeItem(at: copiedArchive) } }

        try Zip.unzipFile(zipURL, destination: staging, overwrite: true, password: nil)
        progress?(0.85)

        // Verify everything required to build a ready-to-run compatibility
        // host exists before marking the runtime installed.
        guard validateInstalledLayout(at: staging) else {
            throw InstallError.invalidArchive("missing or incomplete host, fonts or dylibs")
        }

        try Data(runtimeVersion.utf8).write(
            to: staging.appendingPathComponent(versionMarkerName)
        )

        let destination = installDirectory
        try fm.createDirectory(
            at: destination.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: staging, to: destination)
        progress?(1.0)
    }

    /// Removes installed runtime assets.
    public static func removeInstalledRuntime() {
        try? FileManager.default.removeItem(at: installDirectory)
    }
}
