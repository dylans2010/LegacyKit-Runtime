import Foundation

/// Minimal ZIP archive reader/writer used by LegacyPackaging.
///
/// Reading parses the End Of Central Directory + central directory to list
/// entries (used for validation before delegating extraction to the Zip
/// package). Writing produces stored (uncompressed) entries — valid for IPA
/// payloads and avoids a compression dependency inside the package.
public enum LegacyZip {

    public struct Entry: Sendable, Hashable {
        /// Archive path using forward slashes, e.g. "Payload/App.app/Info.plist".
        public let name: String
        /// Compression method (0 = stored, 8 = deflate).
        public let compressionMethod: UInt16
        public let compressedSize: UInt32
        public let uncompressedSize: UInt32
        /// Offset of the local file header within the archive.
        public let localHeaderOffset: UInt32
        /// CRC-32 of the uncompressed data.
        public let crc32: UInt32
        public let isDirectory: Bool

        public init(name: String, compressionMethod: UInt16, compressedSize: UInt32,
                    uncompressedSize: UInt32, localHeaderOffset: UInt32,
                    crc32: UInt32, isDirectory: Bool) {
            self.name = name
            self.compressionMethod = compressionMethod
            self.compressedSize = compressedSize
            self.uncompressedSize = uncompressedSize
            self.localHeaderOffset = localHeaderOffset
            self.crc32 = crc32
            self.isDirectory = isDirectory
        }
    }

    public enum ZipError: Error, Sendable {
        case notAZipArchive
        case malformedArchive(String)
        case unsafeEntryPath(String)
    }

    // MARK: - Reading

    /// Lists all entries in a ZIP archive without extracting.
    public static func listEntries(at url: URL) throws -> [Entry] {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try listEntries(data: data)
    }

    public static func listEntries(data: Data) throws -> [Entry] {
        guard let eocdOffset = findEOCD(in: data) else {
            throw ZipError.notAZipArchive
        }
        // EOCD layout: sig(4) disk(2) cdDisk(2) entriesDisk(2) entriesTotal(2)
        //               cdSize(4) cdOffset(4) commentLen(2)
        var reader = ByteReaderLE(data: data, offset: eocdOffset + 10)
        let totalEntries = try reader.readUInt16()
        let cdSize = try reader.readUInt32()
        let cdOffset = try reader.readUInt32()
        _ = (totalEntries, cdSize)

        guard cdOffset + cdSize <= UInt32(data.count) else {
            throw ZipError.malformedArchive("central directory out of bounds")
        }

        var entries: [Entry] = []
        var pos = Int(cdOffset)
        while pos + 46 <= data.count {
            let sig = data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
            }
            guard sig == 0x0201_4b50 else { break } // "PK\x01\x02"
            func u16(_ o: Int) -> UInt16 {
                data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos + o, as: UInt16.self) }
            }
            func u32(_ o: Int) -> UInt32 {
                data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: pos + o, as: UInt32.self) }
            }
            let compression = u16(10)
            let crc = u32(16)
            let compressed = u32(20)
            let uncompressed = u32(24)
            let nameLen = Int(u16(28))
            let extraLen = Int(u16(30))
            let commentLen = Int(u16(32))
            let localOffset = u32(42)
            let nameStart = pos + 46
            guard nameStart + nameLen <= data.count else {
                throw ZipError.malformedArchive("bad central directory name")
            }
            let name = String(decoding: data[nameStart..<(nameStart + nameLen)], as: UTF8.self)
            entries.append(Entry(
                name: name,
                compressionMethod: compression,
                compressedSize: compressed,
                uncompressedSize: uncompressed,
                localHeaderOffset: localOffset,
                crc32: crc,
                isDirectory: name.hasSuffix("/")
            ))
            pos = nameStart + nameLen + extraLen + commentLen
        }
        return entries
    }

    /// Validates that every entry path is safe to extract (no traversal,
    /// no absolute paths, no backslash tricks, no NUL bytes).
    public static func validateEntryPaths(_ entries: [Entry]) throws {
        for entry in entries {
            let name = entry.name
            guard !name.isEmpty, !name.contains("\0") else {
                throw ZipError.unsafeEntryPath(name)
            }
            guard !name.hasPrefix("/"), !name.hasPrefix("~") else {
                throw ZipError.unsafeEntryPath(name)
            }
            // Normalize and ensure the path stays relative.
            let normalized = (name as NSString).standardizingPath
            guard !normalized.hasPrefix("/"),
                  !normalized.split(separator: "/").contains("..") else {
                throw ZipError.unsafeEntryPath(name)
            }
            // Reject Windows-style traversal and drive letters.
            guard !name.contains("\\"), !name.contains(":") else {
                throw ZipError.unsafeEntryPath(name)
            }
        }
    }

    /// Finds the End Of Central Directory record by scanning backwards.
    static func findEOCD(in data: Data) -> Int? {
        // EOCD signature: 0x06054b50 ("PK\x05\x06"), min 22 bytes.
        let signature: UInt32 = 0x0605_4b50
        guard data.count >= 22 else { return nil }
        var pos = data.count - 22
        while pos >= 0 {
            let value = data.withUnsafeBytes {
                $0.loadUnaligned(fromByteOffset: pos, as: UInt32.self)
            }
            if value == signature { return pos }
            pos -= 1
            if data.count - pos > 66_000 { break } // EOCD + max comment
        }
        return nil
    }

    // MARK: - Writing

    /// A file to add to an archive.
    public struct FileToAdd: Sendable {
        public let fileURL: URL
        /// Archive path, e.g. "Payload/MyApp.app/Info.plist".
        public let archivePath: String

        public init(fileURL: URL, archivePath: String) {
            self.fileURL = fileURL
            self.archivePath = archivePath
        }
    }

    /// Writes a ZIP archive containing the given files as stored entries.
    /// Returns the number of entries written.
    @discardableResult
    public static func writeArchive(
        to destination: URL,
        files: [FileToAdd]
    ) throws -> Int {
        var entries: [(name: String, data: Data, crc: UInt32)] = []
        entries.reserveCapacity(files.count)
        for file in files {
            let payload = try Data(contentsOf: file.fileURL, options: .mappedIfSafe)
            entries.append((file.archivePath, payload, crc32(of: payload)))
        }

        var archive = Data()
        archive.reserveCapacity(entries.reduce(0) { $0 + $1.data.count + 512 })

        var centralRecords = Data()

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let localOffset = UInt32(archive.count)
            let dosDate = dosDateTime(for: Date())

            // Local file header
            archive.appendLE32(0x0403_4b50) // "PK\x03\x04"
            archive.appendLE16(20)          // version needed
            archive.appendLE16(0x0800)      // UTF-8 flag
            archive.appendLE16(0)           // method: stored
            archive.appendLE16(UInt16(dosDate.time))
            archive.appendLE16(UInt16(dosDate.date))
            archive.appendLE32(entry.crc)
            archive.appendLE32(UInt32(entry.data.count))
            archive.appendLE32(UInt32(entry.data.count))
            archive.appendLE16(UInt16(nameData.count))
            archive.appendLE16(0)           // extra len
            archive.append(nameData)
            archive.append(entry.data)

            // Central directory record
            centralRecords.appendLE32(0x0201_4b50) // "PK\x01\x02"
            centralRecords.appendLE16(20)          // version made by
            centralRecords.appendLE16(20)          // version needed
            centralRecords.appendLE16(0x0800)      // UTF-8 flag
            centralRecords.appendLE16(0)           // method: stored
            centralRecords.appendLE16(UInt16(dosDate.time))
            centralRecords.appendLE16(UInt16(dosDate.date))
            centralRecords.appendLE32(entry.crc)
            centralRecords.appendLE32(UInt32(entry.data.count))
            centralRecords.appendLE32(UInt32(entry.data.count))
            centralRecords.appendLE16(UInt16(nameData.count))
            centralRecords.appendLE16(0) // extra
            centralRecords.appendLE16(0) // comment
            centralRecords.appendLE16(0) // disk number
            centralRecords.appendLE16(0) // internal attrs
            centralRecords.appendLE32(0) // external attrs
            centralRecords.appendLE32(localOffset)
            centralRecords.append(nameData)
        }

        let cdOffset = UInt32(archive.count)
        archive.append(centralRecords)
        let cdSize = UInt32(centralRecords.count)

        // End of central directory
        archive.appendLE32(0x0605_4b50) // "PK\x05\x06"
        archive.appendLE16(0)           // disk
        archive.appendLE16(0)           // cd start disk
        archive.appendLE16(UInt16(entries.count))
        archive.appendLE16(UInt16(entries.count))
        archive.appendLE32(cdSize)
        archive.appendLE32(cdOffset)
        archive.appendLE16(0)           // comment len

        try archive.write(to: destination, options: .atomic)
        return entries.count
    }

    // MARK: - CRC-32 (IEEE)

    /// CRC-32 used by ZIP (polynomial 0xEDB88320, reflected).
    public static func crc32(of data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        data.withUnsafeBytes { ptr in
            for byte in ptr {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
                }
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    /// DOS date/time packed fields for "now".
    private static func dosDateTime(for date: Date) -> (date: UInt16, time: UInt16) {
        let calendar = Calendar(identifier: .gregorian)
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(0, min(127, (c.year ?? 1980) - 1980))
        let dosDate = UInt16(year << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        let dosTime = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | ((c.second ?? 0) / 2))
        return (dosDate, dosTime)
    }
}

private extension Data {
    mutating func appendLE16(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendLE32(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
    mutating func appendLE64(_ value: UInt64) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}

/// Little-endian reader for ZIP structures.
struct ByteReaderLE {
    let data: Data
    var offset: Int

    init(data: Data, offset: Int = 0) {
        self.data = data
        self.offset = offset
    }

    mutating func readUInt16() throws -> UInt16 {
        guard offset + 2 <= data.count else { throw LegacyZip.ZipError.malformedArchive("eocd") }
        defer { offset += 2 }
        return data.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)
        }
    }

    mutating func readUInt32() throws -> UInt32 {
        guard offset + 4 <= data.count else { throw LegacyZip.ZipError.malformedArchive("eocd") }
        defer { offset += 4 }
        return data.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
        }
    }
}
