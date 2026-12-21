import Foundation
import LegacyCore

/// Builds standalone "compatibility host" IPAs that embed a legacy guest
/// application and launch it through LegacyCore on an ARM64 host process.
///
/// The host executable must be supplied by the caller — it is produced by
/// `Scripts/build-host.sh` (a small ARM64 iOS binary that links the LegacyKit
/// runtime). Until that artifact exists, `build` throws
/// `LegacyError.runtimeUnavailable`-style errors rather than emitting a
/// non-functional package.
public struct LKIPABuilder: Sendable {

    /// Describes the prebuilt compatibility host executable.
    public struct HostExecutable: Sendable {
        /// URL of the ARM64 Mach-O host binary on disk.
        public let url: URL
        /// Install name / executable file name inside the .app bundle.
        public let executableName: String
        /// Host bundle identifier template; `{guest}` is replaced by a
        /// sanitized guest identifier suffix when possible.
        public let bundleIdentifier: String
        /// Host display name (usually the guest app's name).
        public let displayName: String

        public init(url: URL, executableName: String = "CompatibilityHost",
                    bundleIdentifier: String = "com.legacykit.host",
                    displayName: String = "Legacy App") {
            self.url = url
            self.executableName = executableName
            self.bundleIdentifier = bundleIdentifier
            self.displayName = displayName
        }
    }

    public struct BuildResult: Sendable {
        /// URL of the produced `.ipa` file.
        public let ipaURL: URL
        /// URL of the staged `.app` bundle (kept for inspection/debugging).
        public let appBundleURL: URL
        /// The configuration embedded in the package.
        public let configuration: LegacyConfiguration
    }

    public init() {}

    /// Builds a standalone compatibility IPA.
    ///
    /// - Parameters:
    ///   - appBundleURL: the guest `.app` bundle (already extracted).
    ///   - host: prebuilt ARM64 host executable descriptor.
    ///   - outputURL: destination `.ipa` path.
    ///   - stagingDirectory: directory used for intermediate files.
    ///   - configuration: runtime configuration to embed.
    ///   - runtimeResourcesDirectory: optional directory containing the
    ///     upstream `dylibs/` and `fonts/` folders; copied into the host app
    ///     under `LegacyResources/Runtime/` when provided.
    ///   - progress: optional progress callback (0...1).
    @discardableResult
    public func build(
        appBundleURL: URL,
        host: HostExecutable,
        outputURL: URL,
        stagingDirectory: URL,
        configuration: LegacyConfiguration = .default,
        runtimeResourcesDirectory: URL? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) throws -> BuildResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: appBundleURL.appendingPathComponent("Info.plist").path) else {
            throw LegacyError.underlying("guest bundle missing Info.plist")
        }
        guard fm.fileExists(atPath: host.url.path) else {
            throw LegacyError.runtimeUnavailable
        }

        // Verify the host binary is a Mach-O we can identify.
        let hostInfo = try MachOParser.parse(url: host.url)
        guard hostInfo.slices.contains(where: { $0.architecture.isNative }) else {
            throw LegacyError.malformedMachO("host executable is not a native ARM64 binary")
        }

        let guestInfo = LegacyGuestMetadata.read(appBundleURL: appBundleURL)
        let displayName = guestInfo.displayName ?? host.displayName

        // Stage the host .app bundle.
        let hostAppName = "\(displayName).app"
        let payloadDir = stagingDirectory.appendingPathComponent("Payload", isDirectory: true)
        let hostApp = payloadDir.appendingPathComponent(hostAppName, isDirectory: true)
        let legacyResources = hostApp.appendingPathComponent("LegacyResources", isDirectory: true)
        let guestCopy = legacyResources.appendingPathComponent(
            "OriginalApplication", isDirectory: true
        )

        try fm.createDirectory(at: hostApp, withIntermediateDirectories: true)
        try fm.createDirectory(at: legacyResources, withIntermediateDirectories: true)
        progress?(0.05)

        // Copy the host executable.
        let hostExecutable = hostApp.appendingPathComponent(host.executableName)
        try fm.copyItem(at: host.url, to: hostExecutable)
        progress?(0.15)

        // Copy the entire guest bundle.
        try fm.copyItem(at: appBundleURL, to: guestCopy)
        progress?(0.4)

        // Copy runtime resources (dylibs/fonts) the emulator needs.
        if let resources = runtimeResourcesDirectory {
            let runtimeDir = legacyResources.appendingPathComponent(
                "Runtime", isDirectory: true
            )
            try fm.createDirectory(at: runtimeDir, withIntermediateDirectories: true)
            for name in ["dylibs", "fonts"] {
                let src = resources.appendingPathComponent(name, isDirectory: true)
                if fm.fileExists(atPath: src.path) {
                    try fm.copyItem(
                        at: src,
                        to: runtimeDir.appendingPathComponent(name, isDirectory: true)
                    )
                }
            }
        }
        progress?(0.5)

        // Copy guest icons that exist as plain files so the host can reuse them.
        for icon in guestInfo.iconFiles {
            let src = appBundleURL.appendingPathComponent(icon)
            if fm.fileExists(atPath: src.path), !icon.contains("/") {
                try? fm.copyItem(at: src, to: hostApp.appendingPathComponent(icon))
            }
        }

        // Write host Info.plist preserving guest metadata.
        var plist: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleExecutable": host.executableName,
            "CFBundleIdentifier": host.bundleIdentifier,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": displayName,
            "CFBundleDisplayName": displayName,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": guestInfo.shortVersion ?? "1.0",
            "CFBundleVersion": guestInfo.bundleVersion ?? "1",
            "LSRequiresIPhoneOS": true,
            "MinimumOSVersion": "14.0",
            "UILaunchStoryboardName": "LaunchScreen",
            "UIRequiredDeviceCapabilities": ["arm64"],
            "UISupportedInterfaceOrientations": guestInfo.supportedOrientations.isEmpty
                ? ["UIInterfaceOrientationPortrait"]
                : guestInfo.supportedOrientations,
            "UIStatusBarStyle": "UIStatusBarStyleDefault",
            "UIViewControllerBasedStatusBarAppearance": false
        ]
        if !guestInfo.iconFiles.isEmpty {
            plist["CFBundleIconFiles"] = guestInfo.iconFiles
        }
        let plistURL = hostApp.appendingPathComponent("Info.plist")
        try plistData(from: plist).write(to: plistURL, options: .atomic)
        progress?(0.55)

        // Write the embedded runtime configuration.
        var config = configuration
        config.guestBundleIdentifier = guestInfo.bundleIdentifier
        config.guestDisplayName = guestInfo.displayName
        config.guestVersion = guestInfo.shortVersion
        if let analysis = try? MachOParser.parse(url: appBundleURL
            .appendingPathComponent(guestInfo.executableName ?? "")) {
            config.guestArchitecture = analysis.preferredSlice?.architecture.rawValue
        }
        let configURL = hostApp.appendingPathComponent("LegacyConfiguration.plist")
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        try encoder.encode(config).write(to: configURL, options: .atomic)
        progress?(0.65)

        // A minimal launch screen storyboard so iOS shows a branded launch.
        let launchDir = hostApp.appendingPathComponent("Base.lproj", isDirectory: true)
        try fm.createDirectory(at: launchDir, withIntermediateDirectories: true)
        try launchScreenStoryboard().write(
            to: launchDir.appendingPathComponent("LaunchScreen.storyboard"),
            atomically: true, encoding: .utf8
        )
        progress?(0.75)

        // Collect every file in Payload/ into archive entries.
        var files: [LegacyZip.FileToAdd] = []
        let enumerator = fm.enumerator(
            at: payloadDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )!
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let rel = fileURL.path.replacingOccurrences(
                of: stagingDirectory.path + "/", with: ""
            )
            files.append(.init(fileURL: fileURL, archivePath: rel))
        }
        progress?(0.85)

        // Write the IPA (stored entries; valid for installation).
        try fm.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        _ = try LegacyZip.writeArchive(to: outputURL, files: files)
        progress?(1.0)

        return BuildResult(
            ipaURL: outputURL,
            appBundleURL: hostApp,
            configuration: config
        )
    }

    /// Embeds guest resources into an existing `.app` bundle for in-signer
    /// execution: copies the guest app into `<app>/LegacyResources/
    /// OriginalApplication` and writes `LegacyConfiguration.plist`. This is
    /// the fallback path when standalone host signing isn't possible.
    @discardableResult
    public func embedGuestResources(
        guestAppBundleURL: URL,
        into hostAppBundleURL: URL,
        configuration: LegacyConfiguration = .default
    ) throws -> URL {
        let fm = FileManager.default
        let resourcesDir = hostAppBundleURL.appendingPathComponent(
            "LegacyResources", isDirectory: true
        )
        let guestCopy = resourcesDir.appendingPathComponent(
            "OriginalApplication", isDirectory: true
        )
        try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: guestCopy.path) {
            try fm.removeItem(at: guestCopy)
        }
        try fm.copyItem(at: guestAppBundleURL, to: guestCopy)

        let guestInfo = LegacyGuestMetadata.read(appBundleURL: guestAppBundleURL)
        var config = configuration
        config.guestBundleIdentifier = guestInfo.bundleIdentifier
        config.guestDisplayName = guestInfo.displayName
        config.guestVersion = guestInfo.shortVersion
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        try encoder.encode(config).write(
            to: hostAppBundleURL.appendingPathComponent("LegacyConfiguration.plist"),
            options: .atomic
        )
        return resourcesDir
    }

    /// Embeds the guest bundle into *itself* for in-signer execution.
    ///
    /// The bundle is first copied to a temporary location (excluding any
    /// previous `LegacyResources`), then placed at
    /// `<app>/LegacyResources/OriginalApplication`. This avoids recursive
    /// self-copy.
    @discardableResult
    public func embedGuestInPlace(
        appBundleURL: URL,
        configuration: LegacyConfiguration = .default
    ) throws -> URL {
        let fm = FileManager.default
        let staging = fm.temporaryDirectory
            .appendingPathComponent("LKEmbed_\(UUID().uuidString)", isDirectory: true)
        let stagedCopy = staging.appendingPathComponent(
            appBundleURL.lastPathComponent, isDirectory: true
        )
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        // Copy the bundle while excluding LegacyResources to prevent recursion.
        try copyBundleExcludingLegacyResources(from: appBundleURL, to: stagedCopy)
        return try embedGuestResources(
            guestAppBundleURL: stagedCopy,
            into: appBundleURL,
            configuration: configuration
        )
    }

    /// Recursive copy that skips `LegacyResources` directories.
    private func copyBundleExcludingLegacyResources(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: src.path, isDirectory: &isDir) else { return }
        if !isDir.boolValue {
            try fm.copyItem(at: src, to: dst)
            return
        }
        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        guard let children = try? fm.contentsOfDirectory(
            at: src, includingPropertiesForKeys: nil
        ) else { return }
        for child in children {
            if child.lastPathComponent == "LegacyResources" { continue }
            try copyBundleExcludingLegacyResources(
                from: child,
                to: dst.appendingPathComponent(child.lastPathComponent)
            )
        }
    }

    // MARK: - Helpers

    private func plistData(from dict: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(
            fromPropertyList: dict, format: .xml, options: 0
        )
    }

    private func launchScreenStoryboard() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <document type="com.apple.InterfaceBuilder3.CocoaTouch.Storyboard.XIB" version="3.0" toolsVersion="12121" systemVersion="16G29" targetRuntime="iOS.CocoaTouch" propertyAccessControl="none" useAutolayout="YES" launchScreen="YES" colorMatched="YES" initialViewController="01J-lp-oVM">
            <dependencies>
                <deployment identifier="iOS"/>
                <plugIn identifier="com.apple.InterfaceBuilder.IBCocoaTouchPlugin" version="12089"/>
            </dependencies>
            <scenes>
                <!--Launch Screen-->
                <scene sceneID="EHf-Iq-7kS">
                    <objects>
                        <viewController id="01J-lp-oVM" sceneMemberID="viewController">
                            <layoutGuides>
                                <viewControllerLayoutGuide type="top" id="Ydg-fD-yQy"/>
                                <viewControllerLayoutGuide type="bottom" id="xbc-2k-c8Z"/>
                            </layoutGuides>
                            <view key="view" contentMode="scaleToFill" id="Ze5-6b-2t3">
                                <rect key="frame" x="0.0" y="0.0" width="375" height="667"/>
                                <autoresizingMask key="autoresizingMask" widthSizable="YES" heightSizable="YES"/>
                                <subviews>
                                    <label opaque="NO" clipsSubviews="YES" userInteractionEnabled="NO" contentMode="left" horizontalHuggingPriority="251" verticalHuggingPriority="251" text="Loading…" textAlignment="center" lineBreakMode="middleTruncation" baselineAdjustment="alignBaselines" adjustsFontSizeToFit="NO" translatesAutoresizingMaskIntoConstraints="NO" id="GJd-Yh-RWb">
                                        <rect key="frame" x="0.0" y="291" width="375" height="42"/>
                                        <fontDescription key="fontDescription" type="system" pointSize="17"/>
                                        <color key="textColor" red="0.5" green="0.5" blue="0.5" alpha="1" colorSpace="custom" customColorSpace="sRGB"/>
                                        <nil key="highlightedColor"/>
                                    </label>
                                </subviews>
                                <color key="backgroundColor" red="1" green="1" blue="1" alpha="1" colorSpace="custom" customColorSpace="sRGB"/>
                                <constraints>
                                    <constraint firstItem="GJd-Yh-RWb" firstAttribute="centerX" secondItem="Ze5-6b-2t3" secondAttribute="centerX" id="1a2-3b-c4d"/>
                                    <constraint firstItem="GJd-Yh-RWb" firstAttribute="centerY" secondItem="Ze5-6b-2t3" secondAttribute="centerY" id="2b3-4c-d5e"/>
                                </constraints>
                            </view>
                        </viewController>
                        <placeholder placeholderIdentifier="IBFirstResponder" id="iYj-Kq-Ea1" userLabel="First Responder" sceneMemberID="firstResponder"/>
                    </objects>
                    <point key="canvasLocation" x="53" y="375"/>
                </scene>
            </scenes>
        </document>
        """
    }
}
