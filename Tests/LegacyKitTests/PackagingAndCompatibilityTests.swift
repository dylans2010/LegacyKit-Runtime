import XCTest
@testable import LegacyCore
@testable import LegacyPackaging

final class LegacyZipTests: XCTestCase {

    func testWriteAndListRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lkzip_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let src = dir.appendingPathComponent("hello.txt")
        try "hello world".write(to: src, atomically: true, encoding: .utf8)

        let zipURL = dir.appendingPathComponent("out.zip")
        let count = try LegacyZip.writeArchive(to: zipURL, files: [
            .init(fileURL: src, archivePath: "Payload/Test.app/hello.txt")
        ])
        XCTAssertEqual(count, 1)

        let entries = try LegacyZip.listEntries(at: zipURL)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries[0].name, "Payload/Test.app/hello.txt")
        XCTAssertEqual(entries[0].uncompressedSize, 11)
        XCTAssertEqual(entries[0].crc32, LegacyZip.crc32(of: Data("hello world".utf8)))
    }

    func testCRC32KnownVector() {
        // CRC-32 of "123456789" is 0xCBF43926.
        XCTAssertEqual(LegacyZip.crc32(of: Data("123456789".utf8)), 0xCBF4_3926)
    }

    func testRejectsTraversalEntries() {
        let evil: [LegacyZip.Entry] = [
            .init(name: "../escape.txt", compressionMethod: 0, compressedSize: 0,
                  uncompressedSize: 0, localHeaderOffset: 0, crc32: 0, isDirectory: false),
            .init(name: "Payload/../../etc/passwd", compressionMethod: 0,
                  compressedSize: 0, uncompressedSize: 0, localHeaderOffset: 0,
                  crc32: 0, isDirectory: false),
            .init(name: "/absolute/path", compressionMethod: 0, compressedSize: 0,
                  uncompressedSize: 0, localHeaderOffset: 0, crc32: 0, isDirectory: false)
        ]
        XCTAssertThrowsError(try LegacyZip.validateEntryPaths(evil))
    }

    func testAcceptsNormalEntries() throws {
        let good: [LegacyZip.Entry] = [
            .init(name: "Payload/App.app/Info.plist", compressionMethod: 8,
                  compressedSize: 100, uncompressedSize: 200, localHeaderOffset: 0,
                  crc32: 0, isDirectory: false),
            .init(name: "Payload/App.app/", compressionMethod: 0,
                  compressedSize: 0, uncompressedSize: 0, localHeaderOffset: 0,
                  crc32: 0, isDirectory: true)
        ]
        try LegacyZip.validateEntryPaths(good)
    }
}

final class CompatibilityAnalyzerTests: XCTestCase {

    /// Creates a fake .app bundle containing a synthetic ARMv7 Mach-O.
    private func makeAppBundle(arch: UInt32 = 12, subtype: UInt32 = 9,
                               encrypted: Bool = false) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lkapp_\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var commands: [MachOFixture.LoadCommand] = [MachOFixture.versionMinIOS()]
        if encrypted { commands.append(MachOFixture.encryptionInfo(cryptID: 1)) }
        commands.append(MachOFixture.loadDylib(
            "/System/Library/Frameworks/UIKit.framework/UIKit"))

        var data = MachOFixture.thinARM(cpuSubType: subtype, commands: commands)
        if arch != 12 {
            // Rewrite cputype.
            data.replaceSubrange(4..<8, with: withUnsafeBytes(of: arch.littleEndian) { Array($0) })
        }

        try data.write(to: dir.appendingPathComponent("TestApp"))
        let plist: [String: Any] = [
            "CFBundleExecutable": "TestApp",
            "CFBundleIdentifier": "com.test.legacy",
            "CFBundleName": "TestApp"
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: dir.appendingPathComponent("Info.plist"))
        return dir
    }

    func testARMv7Supported() throws {
        let bundle = try makeAppBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }
        let report = try LKCompatibilityAnalyzer().analyzeAppBundle(at: bundle)
        XCTAssertEqual(report.status, .supported)
        XCTAssertTrue(report.hasEmulatableSlice)
        XCTAssertFalse(report.hasNativeSlice)
        XCTAssertTrue(report.requiredFrameworks.contains {
            $0.contains("UIKit.framework")
        })
    }

    func testEncryptedUnsupported() throws {
        let bundle = try makeAppBundle(encrypted: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let report = try LKCompatibilityAnalyzer().analyzeAppBundle(at: bundle)
        XCTAssertEqual(report.status, .unsupported)
    }

    func testARM64Native() throws {
        // Build an arm64 Mach-O: 64-bit header.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lkapp64_\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var data = MachOFixture.thinARM(commands: [MachOFixture.versionMinIOS()])
        data.replaceSubrange(0..<4, with: [0xcf, 0xfa, 0xed, 0xfe])
        data.insert(contentsOf: [0,0,0,0], at: 28)
        data.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(0x0100_000C).littleEndian) { Array($0) })
        try data.write(to: dir.appendingPathComponent("TestApp"))
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleExecutable": "TestApp"],
            format: .xml, options: 0
        ).write(to: dir.appendingPathComponent("Info.plist"))

        let report = try LKCompatibilityAnalyzer().analyzeAppBundle(at: dir)
        XCTAssertEqual(report.status, .native)
        XCTAssertTrue(report.hasNativeSlice)
    }

    func testGuestMetadata() throws {
        let bundle = try makeAppBundle()
        defer { try? FileManager.default.removeItem(at: bundle) }
        let info = LegacyGuestMetadata.read(appBundleURL: bundle)
        XCTAssertEqual(info.bundleIdentifier, "com.test.legacy")
        XCTAssertEqual(info.executableName, "TestApp")
    }
}
