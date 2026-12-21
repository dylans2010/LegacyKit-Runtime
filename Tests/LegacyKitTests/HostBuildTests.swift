import XCTest
@testable import LegacyKit

final class HostBuildTests: XCTestCase {
    func testBuildHostApp() throws {
        let fm = FileManager.default
        let guest = URL(fileURLWithPath: "/tmp/ziptest/out/Payload/Touch & Go.app")
        try XCTSkipUnless(fm.fileExists(atPath: guest.path), "fixture missing")
        let hostBin = URL(fileURLWithPath: "/tmp/CompatibilityHost")
        try XCTSkipUnless(fm.fileExists(atPath: hostBin.path), "host binary missing")

        let work = fm.temporaryDirectory.appendingPathComponent("LKHostTest_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }

        let result = try LKIPABuilder().build(
            appBundleURL: guest,
            host: .init(url: hostBin, executableName: "CompatibilityHost",
                        bundleIdentifier: "com.test.touchandgo", displayName: "Touch & Go"),
            outputURL: work.appendingPathComponent("host.ipa"),
            stagingDirectory: work.appendingPathComponent("stage", isDirectory: true),
            configuration: .default,
            runtimeResourcesDirectory: nil
        )
        let app = result.appBundleURL
        print("HOST APP:", app.path)
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: app.appendingPathComponent("Info.plist")), options: [], format: nil) as! [String: Any]
        print("exe:", plist["CFBundleExecutable"]!, "bid:", plist["CFBundleIdentifier"]!, "name:", plist["CFBundleDisplayName"]!)
        for item in try fm.contentsOfDirectory(atPath: app.path) { print("  -", item) }
        let guestDir = app.appendingPathComponent("LegacyResources/OriginalApplication")
        print("guest Info.plist exists:", fm.fileExists(atPath: guestDir.appendingPathComponent("Info.plist").path))
        print("guest exe exists:", fm.fileExists(atPath: guestDir.appendingPathComponent("Touch & Go").path))
        let hostInfo = try MachOParser.parse(url: app.appendingPathComponent("CompatibilityHost"))
        print("host archs:", hostInfo.slices.map { $0.architecture.rawValue })
        let ipaSize = try fm.attributesOfItem(atPath: result.ipaURL.path)[.size] as! Int
        print("ipa size:", ipaSize)
    }
}
