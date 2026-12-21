import XCTest
@testable import LegacyKit

final class TouchAndGoAnalysisTests: XCTestCase {
    func testTouchAndGoAnalysis() throws {
        let appURL = URL(fileURLWithPath: "/tmp/ziptest/out/Payload/Touch & Go.app")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: appURL.path), "fixture missing")
        let report = try LKCompatibilityAnalyzer().analyzeAppBundle(at: appURL)
        print("STATUS:", report.status.rawValue)
        print("native:", report.hasNativeSlice, "emulatable:", report.hasEmulatableSlice)
        print("executables:", report.executables)
        for f in report.findings { print("FINDING:", f.severity.rawValue, f.message) }
    }
}
