import Foundation
import LegacyCore

/// Configuration describing how a legacy guest application should be hosted.
public struct LegacyConfiguration: Codable, Sendable, Equatable {
    /// Guest app bundle identifier (from its Info.plist).
    public var guestBundleIdentifier: String?
    /// Guest display name.
    public var guestDisplayName: String?
    /// Guest version string.
    public var guestVersion: String?
    /// Selected guest architecture for emulation.
    public var guestArchitecture: String?
    /// Whether the compatibility host should auto-launch the guest.
    public var autoLaunchGuest: Bool
    /// Maximum guest memory in megabytes (0 = runtime default).
    public var guestMemoryLimitMB: Int
    /// Whether guest filesystem writes are persisted between launches.
    public var persistGuestData: Bool
    /// Log level for the guest runtime ("debug", "info", "warning", "error").
    public var logLevel: String

    public static let `default` = LegacyConfiguration(
        guestBundleIdentifier: nil,
        guestDisplayName: nil,
        guestVersion: nil,
        guestArchitecture: nil,
        autoLaunchGuest: true,
        guestMemoryLimitMB: 0,
        persistGuestData: true,
        logLevel: "info"
    )

    public init(
        guestBundleIdentifier: String? = nil,
        guestDisplayName: String? = nil,
        guestVersion: String? = nil,
        guestArchitecture: String? = nil,
        autoLaunchGuest: Bool = true,
        guestMemoryLimitMB: Int = 0,
        persistGuestData: Bool = true,
        logLevel: String = "info"
    ) {
        self.guestBundleIdentifier = guestBundleIdentifier
        self.guestDisplayName = guestDisplayName
        self.guestVersion = guestVersion
        self.guestArchitecture = guestArchitecture
        self.autoLaunchGuest = autoLaunchGuest
        self.guestMemoryLimitMB = guestMemoryLimitMB
        self.persistGuestData = persistGuestData
        self.logLevel = logLevel
    }
}

/// Reads metadata from a guest `.app` bundle's Info.plist.
public enum LegacyGuestMetadata {

    public struct Info: Sendable {
        public let bundleIdentifier: String?
        public let displayName: String?
        public let executableName: String?
        public let shortVersion: String?
        public let bundleVersion: String?
        public let minimumOSVersion: String?
        public let supportedOrientations: [String]
        public let iconFiles: [String]

        public init(
            bundleIdentifier: String?, displayName: String?, executableName: String?,
            shortVersion: String?, bundleVersion: String?, minimumOSVersion: String?,
            supportedOrientations: [String], iconFiles: [String]
        ) {
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
            self.executableName = executableName
            self.shortVersion = shortVersion
            self.bundleVersion = bundleVersion
            self.minimumOSVersion = minimumOSVersion
            self.supportedOrientations = supportedOrientations
            self.iconFiles = iconFiles
        }
    }

    /// Extracts display metadata from an app bundle's Info.plist.
    public static func read(appBundleURL: URL) -> Info {
        guard let plist = NSDictionary(
            contentsOf: appBundleURL.appendingPathComponent("Info.plist")
        ) as? [String: Any] else {
            return Info(
                bundleIdentifier: nil, displayName: nil, executableName: nil,
                shortVersion: nil, bundleVersion: nil, minimumOSVersion: nil,
                supportedOrientations: [], iconFiles: []
            )
        }

        func string(_ key: String) -> String? { plist[key] as? String }

        var orientations: [String] = []
        for key in ["UISupportedInterfaceOrientations", "UISupportedInterfaceOrientations~ipad"] {
            if let values = plist[key] as? [String] { orientations.append(contentsOf: values) }
        }

        var icons: [String] = []
        if let files = plist["CFBundleIconFiles"] as? [String] { icons.append(contentsOf: files) }
        if let primary = plist["CFBundlePrimaryIcon"] as? [String: Any],
           let files = primary["CFBundleIconFiles"] as? [String] {
            icons.append(contentsOf: files)
        }
        if let name = plist["CFBundleIconName"] as? String { icons.append(name) }

        // Fall back to well-known icon file names present in the bundle root.
        let fm = FileManager.default
        for candidate in ["Icon.png", "icon.png", "AppIcon.png", "iTunesArtwork"] {
            if fm.fileExists(atPath: appBundleURL.appendingPathComponent(candidate).path) {
                icons.append(candidate)
            }
        }

        return Info(
            bundleIdentifier: string("CFBundleIdentifier"),
            displayName: string("CFBundleDisplayName") ?? string("CFBundleName"),
            executableName: string("CFBundleExecutable"),
            shortVersion: string("CFBundleShortVersionString"),
            bundleVersion: string("CFBundleVersion"),
            minimumOSVersion: string("MinimumOSVersion"),
            supportedOrientations: Array(Set(orientations)).sorted(),
            iconFiles: Array(Set(icons)).sorted()
        )
    }
}
