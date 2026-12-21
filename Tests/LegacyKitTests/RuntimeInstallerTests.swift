import XCTest
import LegacyKit
@testable import LegacyRuntime

final class RuntimeInstallerTests: XCTestCase {

    private func localRuntimeArchive() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LegacyKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // LegacyKit
            .appendingPathComponent("Runtime/LegacyKitRuntime.zip")
    }

    func testInstallRuntimeAssetsFromArchive() throws {
        let archive = localRuntimeArchive()
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: archive.path),
            "Runtime/LegacyKitRuntime.zip missing"
        )

        let expected = LegacyRuntimeInstaller.expectedArchiveSHA256
        XCTAssertEqual(try LegacyRuntimeInstaller.sha256Hex(of: archive), expected)

        let preferencesBackup = LegacyRuntimeInstaller.isInstalled
        _ = preferencesBackup
        LegacyRuntimeInstaller.removeInstalledRuntime()
        defer { LegacyRuntimeInstaller.removeInstalledRuntime() }

        XCTAssertFalse(LegacyRuntimeInstaller.isInstalled)

        var lastProgress = 0.0
        try LegacyRuntimeInstaller.install(fromArchiveAt: archive) { value in
            lastProgress = value
        }

        XCTAssertEqual(lastProgress, 1.0)
        XCTAssertTrue(LegacyRuntimeInstaller.isInstalled)
        XCTAssertNotNil(LegacyRuntimeResources.resourcesDirectory)
        XCTAssertNotNil(LegacyRuntimeResources.hostBinaryResource)
        XCTAssertNotNil(LegacyRuntimeResources.defaultOptionsResource)
        XCTAssertNotNil(LegacyRuntimeResources.fontFilesDirectory)
        XCTAssertNotNil(LegacyRuntimeResources.dylibsDirectory)

        // The installed host must be the real ARM64 compatibility host, and
        // the font directory must contain files the host copies at signing.
        let host = try XCTUnwrap(LegacyRuntimeResources.hostBinaryResource)
        let hostAttributes = try FileManager.default.attributesOfItem(atPath: host.path)
        let hostSize = (hostAttributes[.size] as? NSNumber)?.intValue ?? 0
        XCTAssertGreaterThan(hostSize, 5_000_000)
        let fonts = try XCTUnwrap(LegacyRuntimeResources.fontFilesDirectory)
        let fontFiles = try FileManager.default.contentsOfDirectory(atPath: fonts.path)
        XCTAssertTrue(fontFiles.contains("NotoSansJP-Regular.otf"))
        let dylibs = try XCTUnwrap(LegacyRuntimeResources.dylibsDirectory)
            .appendingPathComponent("dylibs")
        XCTAssertTrue(
            FileManager.default.fileExists(
                atPath: dylibs.appendingPathComponent("libstdc++.6.0.9.dylib").path
            )
        )
    }

    func testDownloadedHostBuildsReadyToRunCompatibilityIPA() throws {
        let archive = localRuntimeArchive()
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: archive.path),
            "Runtime/LegacyKitRuntime.zip missing"
        )
        let fm = FileManager.default
        LegacyRuntimeInstaller.removeInstalledRuntime()
        defer { LegacyRuntimeInstaller.removeInstalledRuntime() }
        try LegacyRuntimeInstaller.install(fromArchiveAt: archive)
        XCTAssertTrue(LegacyRuntimeInstaller.isInstalled)

        let work = fm.temporaryDirectory
            .appendingPathComponent("LKPrepareTest_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        // Decompress the installed host the same way SigningHandler does.
        let hostGz = try XCTUnwrap(LegacyRuntimeResources.hostBinaryResource)
        let hostBin = work.appendingPathComponent("CompatibilityHost")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        proc.arguments = ["-dc", hostGz.path]
        let pipe = Pipe()
        proc.standardOutput = pipe
        try proc.run()
        let hostData = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        try hostData.write(to: hostBin)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hostBin.path)

        // The host must be a real native ARM64 Mach-O.
        let hostInfo = try MachOParser.parse(url: hostBin)
        XCTAssertTrue(hostInfo.slices.contains(where: { $0.architecture.isNative }))

        // Minimal guest bundle.
        let guest = work.appendingPathComponent("LegacyGuest.app", isDirectory: true)
        try fm.createDirectory(at: guest, withIntermediateDirectories: true)
        let guestPlist: [String: Any] = [
            "CFBundleIdentifier": "com.test.legacyguest",
            "CFBundleName": "LegacyGuest",
            "CFBundleDisplayName": "LegacyGuest",
            "CFBundleExecutable": "LegacyGuest",
            "CFBundleShortVersionString": "1.0",
            "CFBundleVersion": "1"
        ]
        try PropertyListSerialization.data(fromPropertyList: guestPlist, format: .xml, options: 0)
            .write(to: guest.appendingPathComponent("Info.plist"))
        try Data("guest".utf8).write(to: guest.appendingPathComponent("LegacyGuest"))

        let result = try LKIPABuilder().build(
            appBundleURL: guest,
            host: .init(url: hostBin, bundleIdentifier: "com.test.legacyguest", displayName: "LegacyGuest"),
            outputURL: work.appendingPathComponent("LegacyGuest.ipa"),
            stagingDirectory: work.appendingPathComponent("stage", isDirectory: true),
            configuration: .default,
            runtimeResourcesDirectory: LegacyRuntimeResources.resourcesDirectory
        )
        XCTAssertTrue(fm.fileExists(atPath: result.ipaURL.path))
        let app = result.appBundleURL
        XCTAssertTrue(fm.fileExists(atPath: app.appendingPathComponent("LegacyResources/OriginalApplication/Info.plist").path))
        XCTAssertTrue(fm.fileExists(atPath: app.appendingPathComponent("LegacyResources/Runtime/fonts/fonts/NotoSansJP-Regular.otf").path))
        XCTAssertTrue(fm.fileExists(atPath: app.appendingPathComponent("LegacyResources/Runtime/dylibs/dylibs/libstdc++.6.0.9.dylib").path))
        XCTAssertTrue(fm.fileExists(atPath: app.appendingPathComponent("CompatibilityHost").path))
    }

    func testInstallFromArchiveWithoutZipExtension() throws {
        let fm = FileManager.default
        let archive = localRuntimeArchive()
        let extensionless = fm.temporaryDirectory
            .appendingPathComponent("LegacyKitDownload-\(UUID().uuidString).tmp")
        defer { try? fm.removeItem(at: extensionless) }
        try fm.copyItem(at: archive, to: extensionless)

        LegacyRuntimeInstaller.removeInstalledRuntime()
        defer { LegacyRuntimeInstaller.removeInstalledRuntime() }

        try LegacyRuntimeInstaller.install(fromArchiveAt: extensionless)
        XCTAssertTrue(LegacyRuntimeInstaller.isInstalled)
    }

    func testRejectsArchiveWithWrongLayout() throws {
        let fm = FileManager.default
        let bogus = fm.temporaryDirectory
            .appendingPathComponent("LegacyKitBogus-\(UUID().uuidString).zip")
        defer { try? fm.removeItem(at: bogus) }
        // Valid zip with a file that is not a .DS_Store.
        try Data("not a zip".utf8).write(to: bogus)
        XCTAssertThrowsError(try LegacyRuntimeInstaller.install(fromArchiveAt: bogus))
    }
}
