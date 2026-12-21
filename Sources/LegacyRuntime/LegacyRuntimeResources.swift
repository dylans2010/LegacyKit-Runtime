import Foundation

/// Locates the runtime resources (guest dylibs, fonts and compatibility host)
/// that Portal downloads on demand through `LegacyRuntimeInstaller`.
///
/// The assets are not bundled with the app. They live in
/// `<Application Support>/LegacyKit/Runtime` after installation.
public enum LegacyRuntimeResources {

    /// Directory containing the installed runtime assets, or nil when the
    /// runtime has not been installed yet.
    public static var resourcesDirectory: URL? {
        let directory = LegacyRuntimeInstaller.installDirectory
        return FileManager.default.fileExists(atPath: directory.path) ? directory : nil
    }

    /// URL of the guest dylibs directory (`dylibs/dylibs/...`), if present.
    public static var dylibsDirectory: URL? {
        resourcesDirectory?.appendingPathComponent("dylibs", isDirectory: true)
    }

    /// URL of the fonts directory (`fonts/fonts/...`), if present.
    public static var fontsDirectory: URL? {
        resourcesDirectory?.appendingPathComponent("fonts", isDirectory: true)
    }

    /// Gzipped ARM64 compatibility-host executable, if installed.
    /// Decompress before use; it is stored compressed so the Mach-O does not
    /// sit inside the host app's bundle where platform validators look for it.
    public static var hostBinaryResource: URL? {
        resourcesDirectory?.appendingPathComponent("host/CompatibilityHost.gz")
    }

    /// Upstream default options file, if installed.
    public static var defaultOptionsResource: URL? {
        resourcesDirectory?.appendingPathComponent("DefaultOptions.txt")
    }

    /// Directory containing the actual font files. The layout is
    /// `fonts/fonts/*` (mirroring the upstream `fonts/` folder).
    public static var fontFilesDirectory: URL? {
        fontsDirectory?.appendingPathComponent("fonts", isDirectory: true)
    }
}
