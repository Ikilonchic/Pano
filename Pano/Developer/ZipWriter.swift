import Foundation

nonisolated enum ZipWriterError: LocalizedError {
    case tooManyFiles
    case archiveTooLarge
    case cannotCreate

    var errorDescription: String? {
        switch self {
        case .tooManyFiles: return String(localized: "Too many files for one archive.")
        case .archiveTooLarge: return String(localized: "The archive is larger than 4 GB. Delete some projects and try again.")
        case .cannotCreate: return String(localized: "Couldn't create the archive.")
        }
    }
}

/// Store-only ZIP (no compression: PNG and JPEG are already compressed) with CRC-32. Files are streamed
/// one at a time; only the central directory is kept in memory. No ZIP64: up to 65,535 files and 4 GB.
nonisolated enum ZipWriter {

    private static let maxEntries = Int(UInt16.max)
    private static let maxOffset = UInt64(UInt32.max)
    /// Format version 2.0; flag 0x0800 marks UTF-8 file names.
    private static let version: UInt16 = 20
    private static let utf8Flag: UInt16 = 0x0800

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ bytes: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        bytes.withUnsafeBytes { raw in
            for b in raw { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        }
        return c ^ 0xFFFF_FFFF
    }

    /// Archives all files under `root` recursively; entry names are `entryPrefix` + path relative to `root`.
    static func archive(directory root: URL, entryPrefix: String, to destination: URL) throws {
        let fm = FileManager.default
        let relativePaths = (fm.enumerator(atPath: root.path)?.allObjects as? [String] ?? [])
            .filter { path in
                var isDirectory: ObjCBool = false
                return fm.fileExists(atPath: root.appendingPathComponent(path).path, isDirectory: &isDirectory)
                    && !isDirectory.boolValue
            }
            .sorted()
        guard relativePaths.count <= maxEntries else { throw ZipWriterError.tooManyFiles }

        guard fm.createFile(atPath: destination.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: destination) else { throw ZipWriterError.cannotCreate }
        do {
            var central = Data()
            var offset: UInt64 = 0
            for path in relativePaths {
                let url = root.appendingPathComponent(path)
                let contents = try Data(contentsOf: url)
                let name = Data((entryPrefix + path).utf8)
                guard offset + UInt64(contents.count) + UInt64(name.count) + 30 < maxOffset else {
                    throw ZipWriterError.archiveTooLarge
                }
                let crc = crc32(contents)
                let size = UInt32(contents.count)
                let (time, date) = dosDateTime(modificationDate(url))
                var local = Data()
                local += le32(0x0403_4B50) + le16(version) + le16(utf8Flag) + le16(0) + le16(time) + le16(date)
                local += le32(crc) + le32(size) + le32(size) + le16(UInt16(name.count)) + le16(0) + name
                try handle.write(contentsOf: local)
                try handle.write(contentsOf: contents)

                central += le32(0x0201_4B50) + le16(version) + le16(version) + le16(utf8Flag) + le16(0)
                central += le16(time) + le16(date) + le32(crc) + le32(size) + le32(size)
                central += le16(UInt16(name.count)) + le16(0) + le16(0) + le16(0) + le16(0)
                central += le32(0) + le32(UInt32(offset)) + name
                offset += UInt64(local.count + contents.count)
            }
            guard offset + UInt64(central.count) < maxOffset else { throw ZipWriterError.archiveTooLarge }
            let count = UInt16(relativePaths.count)
            var end = Data()
            end += le32(0x0605_4B50) + le16(0) + le16(0) + le16(count) + le16(count)
            end += le32(UInt32(central.count)) + le32(UInt32(offset)) + le16(0)
            try handle.write(contentsOf: central)
            try handle.write(contentsOf: end)
            try handle.close()
        } catch {
            try? handle.close()
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    private static func modificationDate(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
    }

    /// MS-DOS time and date (local time, years since 1980, 2-second resolution).
    private static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max((c.year ?? 1980) - 1980, 0), 127)
        let time = ((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2)
        let day = (year << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1)
        return (UInt16(time), UInt16(day))
    }

    private static func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    private static func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
}
