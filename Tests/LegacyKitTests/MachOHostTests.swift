import XCTest
@testable import LegacyCore

final class MachOHostTests: XCTestCase {
    func testParseHost() throws {
        let url = URL(fileURLWithPath: "/tmp/CompatibilityHost")
        do {
            let info = try MachOParser.parse(url: url)
            print("slices:", info.slices.map { "\($0.architecture.rawValue)" })
        } catch {
            print("PARSE ERROR:", error)
            throw error
        }
    }
}
