import Foundation

// MARK: - ZIP writer (Yingxia `CachedExportWriter.archive`)
//
// HLS and DASH songs are kept as a playlist beside their segments,
// so the folder is packed into one ZIP — Yingxia `CachedExport`
// (`Sources/TVCore/CachedExport.swift:17-19`): "HLS and DASH are
// kept as a playlist beside their segments, so the folder is packed
// into one ZIP". `CachedExportWriter.archive` (`:264-284`) uses
// `NSFileCoordinator` to read the folder, which Core cannot use:
// Core compiles on Linux, where `NSFileCoordinator` does not exist.
// This writer is therefore pure Swift: stored (uncompressed) entries
// with CRC-32, which any unzip tool reads. Segments are already
// compressed media, so storing them costs almost nothing in size
// and keeps the writer small. Only the song folder's files are
// packed, in sorted relative-path order; directory entries are not
// needed — readers rebuild them from the file paths.

public enum ZipArchive {

    /// Packs `folder` (and everything under it) into a new ZIP at
    /// `destination`, overwriting it. Throws when a file cannot be
    /// read or the archive cannot be written.
    public static func writeZip(folder: URL, to destination: URL) throws {
        let manager = FileManager.default
        guard let enumerator = manager.enumerator(
            at: folder,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { throw ZipError.unreadableFolder }
        var files: [(relative: String, url: URL, date: Date)] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard values?.isDirectory != true else { continue }
            let relative = url.path.replacingOccurrences(of: folder.path + "/", with: "")
            files.append((relative: relative, url: url, date: values?.contentModificationDate ?? Date(timeIntervalSince1970: 0)))
        }
        files.sort { $0.relative < $1.relative }

        guard manager.createFile(atPath: destination.path, contents: nil) else { throw ZipError.writeFailed }
        guard let handle = FileHandle(forWritingAtPath: destination.path) else { throw ZipError.writeFailed }
        defer { try? handle.close() }
        var central: [(name: Data, crc: UInt32, size: UInt32, offset: UInt32, time: UInt16, date: UInt16)] = []
        do {
            for file in files {
                let data = try Data(contentsOf: file.url)
                let name = Data(file.relative.utf8)
                let crc = crc32(data)
                let size = UInt32(data.count)
                let (dosTime, dosDate) = dosDateTime(file.date)
                let offset = UInt32(try handle.offset())
                var header = Data()
                header.appendUInt32(0x04034b50) // local file header
                header.appendUInt16(20)         // version needed
                header.appendUInt16(0x0800)     // UTF-8 file names
                header.appendUInt16(0)          // stored, no compression
                header.appendUInt16(dosTime)
                header.appendUInt16(dosDate)
                header.appendUInt32(crc)
                header.appendUInt32(size)       // compressed size
                header.appendUInt32(size)       // uncompressed size
                header.appendUInt16(UInt16(name.count))
                header.appendUInt16(0)          // no extra field
                header.append(name)
                try handle.write(contentsOf: header)
                try handle.write(contentsOf: data)
                central.append((name: name, crc: crc, size: size, offset: offset, time: dosTime, date: dosDate))
            }
            let centralOffset = UInt32(try handle.offset())
            var directory = Data()
            for entry in central {
                directory.appendUInt32(0x02014b50) // central directory
                directory.appendUInt16(20)         // version made by (MS-DOS)
                directory.appendUInt16(20)         // version needed
                directory.appendUInt16(0x0800)     // UTF-8 file names
                directory.appendUInt16(0)          // stored
                directory.appendUInt16(entry.time)
                directory.appendUInt16(entry.date)
                directory.appendUInt32(entry.crc)
                directory.appendUInt32(entry.size)
                directory.appendUInt32(entry.size)
                directory.appendUInt16(UInt16(entry.name.count))
                directory.appendUInt16(0)          // no extra field
                directory.appendUInt16(0)          // no comment
                directory.appendUInt16(0)          // disk 0
                directory.appendUInt16(0)          // internal attributes
                directory.appendUInt32(0)          // external attributes
                directory.appendUInt32(entry.offset)
                directory.append(entry.name)
            }
            try handle.write(contentsOf: directory)
            let centralSize = UInt32(try handle.offset()) - centralOffset
            var end = Data()
            end.appendUInt32(0x06054b50) // end of central directory
            end.appendUInt16(0)          // disk 0
            end.appendUInt16(0)          // central directory disk
            end.appendUInt16(UInt16(central.count))
            end.appendUInt16(UInt16(central.count))
            end.appendUInt32(centralSize)
            end.appendUInt32(centralOffset)
            end.appendUInt16(0)          // no comment
            try handle.write(contentsOf: end)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }

    /// CRC-32 (IEEE 802.3), the checksum ZIP stores per entry.
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = (crc >> 8) ^ crcTable[Int((crc ^ UInt32(byte)) & 0xFF)]
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static let crcTable: [UInt32] = {
        (0..<256).map { index in
            var value = UInt32(index)
            for _ in 0..<8 {
                value = (value & 1) == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1
            }
            return value
        }
    }()

    /// A date as the DOS time/date pair ZIP stores (seconds / 2,
    /// years from 1980, clamped to the representable range).
    static func dosDateTime(_ date: Date) -> (time: UInt16, date: UInt16) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? calendar.timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = min(max(parts.year ?? 1980, 1980), 2107)
        let hour = parts.hour ?? 0
        let minute = parts.minute ?? 0
        let second = (parts.second ?? 0) / 2
        let month = parts.month ?? 1
        let day = parts.day ?? 1
        let time = UInt16((hour << 11) | (minute << 5) | second)
        let dosDate = UInt16(((year - 1980) << 9) | (month << 5) | day)
        return (time, dosDate)
    }
}

public enum ZipError: Error, LocalizedError {
    case unreadableFolder
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .unreadableFolder: return "The cached folder cannot be read."
        case .writeFailed: return "The export archive cannot be written."
        }
    }
}

private extension Data {
    mutating func appendUInt16(_ value: UInt16) {
        var little = value.littleEndian
        append(Data(bytes: &little, count: MemoryLayout<UInt16>.size))
    }

    mutating func appendUInt32(_ value: UInt32) {
        var little = value.littleEndian
        append(Data(bytes: &little, count: MemoryLayout<UInt32>.size))
    }
}
