import Foundation
import Zip
import LegacyCore

/// Locates and safely extracts the application bundle inside an IPA.
public enum IPAExtractor {

    /// Errors specific to IPA extraction.
    public enum ExtractionError: Error, Sendable {
        case noAppBundleFound
        case unsafeArchive(String)
    }

    /// Extracts an IPA into `destination` and returns the URL of the `.app`
    /// bundle inside `Payload/`.
    ///
    /// Extraction is two-phase: the central directory is validated for path
    /// traversal *before* any bytes are written to disk.
    @discardableResult
    public static func extractAppBundle(
        from ipaURL: URL,
        to destination: URL
    ) throws -> URL {
        // Phase 1: validate archive structure and entry paths.
        let entries = try LegacyZip.listEntries(at: ipaURL)
        guard !entries.isEmpty else {
            throw LegacyError.invalidArchive("empty archive")
        }
        do {
            try LegacyZip.validateEntryPaths(entries)
        } catch LegacyZip.ZipError.unsafeEntryPath(let path) {
            throw ExtractionError.unsafeArchive(path)
        }

        // Phase 2: delegate inflation to the Zip package.
        try FileManager.default.createDirectory(
            at: destination, withIntermediateDirectories: true
        )
        try Zip.unzipFile(
            ipaURL,
            destination: destination,
            overwrite: true,
            password: nil
        )

        // Locate Payload/*.app
        let payload = destination.appendingPathComponent("Payload", isDirectory: true)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: payload, includingPropertiesForKeys: nil
        ) else {
            throw ExtractionError.noAppBundleFound
        }
        guard let appBundle = contents.first(where: {
            $0.pathExtension == "app" &&
            FileManager.default.fileExists(
                atPath: $0.appendingPathComponent("Info.plist").path
            )
        }) else {
            throw ExtractionError.noAppBundleFound
        }
        return appBundle
    }

    /// Finds the `.app` bundle inside an already-extracted IPA payload
    /// directory (the directory that contains `Payload/`).
    public static func locateAppBundle(inExtractedPayload root: URL) throws -> URL {
        let payload = root.appendingPathComponent("Payload", isDirectory: true)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: payload, includingPropertiesForKeys: nil
        ) else {
            throw ExtractionError.noAppBundleFound
        }
        guard let appBundle = contents.first(where: {
            $0.pathExtension == "app"
        }) else {
            throw ExtractionError.noAppBundleFound
        }
        return appBundle
    }
}
