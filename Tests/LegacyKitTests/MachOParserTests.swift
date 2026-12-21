import XCTest
@testable import LegacyCore

/// Builds minimal Mach-O binaries in memory for parser tests.
enum MachOFixture {

    struct LoadCommand {
        let cmd: UInt32
        let payload: [UInt8]
    }

    /// Builds a thin 32-bit Mach-O (little-endian).
    static func thinARM(
        cpuSubType: UInt32 = 9, // CPU_SUBTYPE_ARM_V7
        fileType: UInt32 = 2,   // MH_EXECUTE
        commands: [LoadCommand] = []
    ) -> Data {
        var data = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }

        let sizeofcmds = commands.reduce(0) { $0 + 8 + $1.payload.count }
        u32(0xfeedface) // MH_MAGIC
        u32(12)         // CPU_TYPE_ARM
        u32(cpuSubType)
        u32(fileType)
        u32(UInt32(commands.count))
        u32(UInt32(sizeofcmds))
        u32(0)          // flags

        for command in commands {
            u32(command.cmd)
            u32(UInt32(8 + command.payload.count))
            data.append(contentsOf: command.payload)
        }
        return data
    }

    static func versionMinIOS(_ raw: UInt32 = 0x0007_0100) -> LoadCommand {
        // version, sdk
        var p = Data()
        withUnsafeBytes(of: raw.littleEndian) { p.append(contentsOf: $0) }
        withUnsafeBytes(of: raw.littleEndian) { p.append(contentsOf: $0) }
        return LoadCommand(cmd: 0x25, payload: [UInt8](p)) // LC_VERSION_MIN_IPHONEOS
    }

    static func encryptionInfo(cryptID: UInt32) -> LoadCommand {
        var p = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { p.append(contentsOf: $0) } }
        u32(0)      // cryptoff
        u32(0x1000) // cryptsize
        u32(cryptID)
        return LoadCommand(cmd: 0x21, payload: [UInt8](p)) // LC_ENCRYPTION_INFO
    }

    static func loadDylib(_ path: String) -> LoadCommand {
        var p = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { p.append(contentsOf: $0) } }
        u32(24)     // name offset (from cmd start)
        u32(2)      // timestamp
        u32(0)      // current version
        u32(0)      // compat version
        p.append(contentsOf: path.utf8)
        p.append(0)
        while p.count % 4 != 0 { p.append(0) }
        return LoadCommand(cmd: 0xc, payload: [UInt8](p)) // LC_LOAD_DYLIB
    }

    /// Builds a fat binary wrapping the given thin slices.
    static func fat(slices: [(cpuType: UInt32, cpuSubType: UInt32, data: Data)]) -> Data {
        var out = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.bigEndian) { out.append(contentsOf: $0) } }
        u32(0xcafebabe) // FAT_MAGIC
        u32(UInt32(slices.count))
        var offset = 8 + 20 * slices.count
        var records: [(UInt32, UInt32, UInt32, UInt32)] = []
        for slice in slices {
            records.append((slice.cpuType, slice.cpuSubType, UInt32(offset), UInt32(slice.data.count)))
            offset += slice.data.count
        }
        for (ct, cst, off, size) in records {
            u32(ct); u32(cst); u32(off); u32(size); u32(12) // align
        }
        for slice in slices { out.append(slice.data) }
        return out
    }
}

final class MachOParserTests: XCTestCase {

    func testThinARMv7() throws {
        let data = MachOFixture.thinARM(cpuSubType: 9)
        let macho = try MachOParser.parse(data: data)
        XCTAssertFalse(macho.isFat)
        XCTAssertEqual(macho.slices.count, 1)
        XCTAssertEqual(macho.slices[0].architecture, .armv7)
    }

    func testThinARMv6AndV7S() throws {
        XCTAssertEqual(
            try MachOParser.parse(data: MachOFixture.thinARM(cpuSubType: 6))
                .slices[0].architecture, .armv6
        )
        XCTAssertEqual(
            try MachOParser.parse(data: MachOFixture.thinARM(cpuSubType: 11))
                .slices[0].architecture, .armv7s
        )
    }

    func testThinARM64() throws {
        var data = MachOFixture.thinARM(cpuSubType: 0)
        // Rewrite as 64-bit header: magic_64 + reserved word.
        data.replaceSubrange(0..<4, with: [0xcf, 0xfa, 0xed, 0xfe]) // MH_MAGIC_64 LE bytes
        data.insert(contentsOf: [0,0,0,0], at: 28) // reserved
        // cputype at offset 4
        data.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(0x0100_000C).littleEndian) { Array($0) })
        let macho = try MachOParser.parse(data: data)
        XCTAssertEqual(macho.slices[0].architecture, .arm64)
    }

    func testFatBinaryPrefersEmulatable() throws {
        let armv7 = MachOFixture.thinARM(cpuSubType: 9)
        var arm64 = MachOFixture.thinARM(cpuSubType: 0)
        arm64.replaceSubrange(0..<4, with: [0xcf, 0xfa, 0xed, 0xfe])
        arm64.insert(contentsOf: [0,0,0,0], at: 28)
        arm64.replaceSubrange(4..<8, with: withUnsafeBytes(of: UInt32(0x0100_000C).littleEndian) { Array($0) })

        let fat = MachOFixture.fat(slices: [
            (0x0100_000C, 0, arm64),
            (12, 9, armv7)
        ])
        let macho = try MachOParser.parse(data: fat)
        XCTAssertTrue(macho.isFat)
        XCTAssertEqual(macho.slices.count, 2)
        XCTAssertEqual(macho.preferredSlice?.architecture, .armv7)
    }

    func testEncryptionDetection() throws {
        let data = MachOFixture.thinARM(commands: [MachOFixture.encryptionInfo(cryptID: 1)])
        let macho = try MachOParser.parse(data: data)
        XCTAssertTrue(macho.slices[0].isEncrypted)
    }

    func testLoadDylibAndVersion() throws {
        let data = MachOFixture.thinARM(commands: [
            MachOFixture.loadDylib("/System/Library/Frameworks/UIKit.framework/UIKit"),
            MachOFixture.versionMinIOS()
        ])
        let macho = try MachOParser.parse(data: data)
        let slice = macho.slices[0]
        XCTAssertTrue(slice.importedLibraries.contains("/System/Library/Frameworks/UIKit.framework/UIKit"))
        XCTAssertEqual(slice.minimumOSVersion?.majorVersion, 7)
        XCTAssertEqual(slice.minimumOSVersion?.minorVersion, 1)
    }

    func testMalformedMagic() {
        XCTAssertThrowsError(try MachOParser.parse(data: Data([1,2,3,4]))) { error in
            guard case LegacyError.malformedMachO = error else {
                return XCTFail("expected malformedMachO, got \(error)")
            }
        }
    }

    func testTruncated() {
        XCTAssertThrowsError(try MachOParser.parse(data: Data([0xce, 0xfa, 0xed, 0xfe])))
    }
}
