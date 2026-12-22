import Compression
import Foundation

/// Reads the files in a zip archive held in memory. Aozora Bunko publishes its catalogue
/// and every text as a small zip, and an EPUB is one. Only what those need is handled:
/// files stored as they are or deflated, with no encryption and no zip64.
enum ZipReader {
    enum ZipError: Error, Equatable {
        /// Not a zip archive, or one cut short.
        case notAnArchive
        /// Compressed in a way this reader does not handle.
        case unsupported
        /// A file did not unpack to the size the archive gives for it.
        case corrupt
    }

    struct Entry: Equatable {
        let name: String
        let data: Data
    }

    /// The largest file this reader will unpack. The catalogue is 17 MB; nothing Aozora
    /// publishes as text comes near this.
    static let sizeLimit = 64 * 1024 * 1024

    /// Every file in the archive, in the archive's order. Folders are left out.
    static func entries(in archive: Data) throws -> [Entry] {
        let archive = try Archive(archive)
        return try archive.items.map { Entry(name: $0.name, data: try archive.data(for: $0)) }
    }

    /// An archive's list of files, read without unpacking any of them, so a caller can
    /// take the few it wants one at a time. The archive's bytes are read in place: with
    /// mapped data, a large archive is never copied into memory.
    struct Archive {
        /// A file in the archive, as its directory describes it.
        struct Item: Equatable {
            let name: String
            /// The file's size once unpacked.
            let size: Int
            fileprivate let packed: Int
            fileprivate let method: Int
            fileprivate let isEncrypted: Bool
            fileprivate let header: Int
        }

        /// Every file, in the archive's order. Folders are left out.
        let items: [Item]
        private let bytes: Data

        init(_ archive: Data) throws {
            bytes = archive
            let count = archive.count
            // The directory is found from the record at the archive's end, which may be
            // followed by a comment.
            guard count >= 22 else { throw ZipError.notAnArchive }
            var end = count - 22
            let earliest = max(0, count - 22 - 0xFFFF)
            while end >= earliest, Self.u32(archive, end) != 0x0605_4B50 { end -= 1 }
            guard end >= earliest else { throw ZipError.notAnArchive }
            let total = Self.u16(archive, end + 10)
            var cursor = Self.u32(archive, end + 16)

            var items: [Item] = []
            for _ in 0..<total {
                guard cursor + 46 <= count, Self.u32(archive, cursor) == 0x0201_4B50 else { throw ZipError.notAnArchive }
                let flags = Self.u16(archive, cursor + 8)
                let nameLength = Self.u16(archive, cursor + 28)
                let extraLength = Self.u16(archive, cursor + 30)
                let commentLength = Self.u16(archive, cursor + 32)
                guard cursor + 46 + nameLength <= count else { throw ZipError.notAnArchive }
                let nameBytes = archive.subdata(in: (archive.startIndex + cursor + 46)..<(archive.startIndex + cursor + 46 + nameLength))
                // Bit 11 marks a UTF-8 name; older archives from Japan use Shift_JIS.
                let name = (flags & 0x800 != 0 ? String(data: nameBytes, encoding: .utf8) : nil)
                    ?? String(data: nameBytes, encoding: .shiftJIS)
                    ?? String(decoding: nameBytes, as: UTF8.self)
                let item = Item(
                    name: name, size: Self.u32(archive, cursor + 24), packed: Self.u32(archive, cursor + 20),
                    method: Self.u16(archive, cursor + 10), isEncrypted: flags & 0x1 != 0,
                    header: Self.u32(archive, cursor + 42))
                cursor += 46 + nameLength + extraLength + commentLength
                if !name.hasSuffix("/") { items.append(item) }
            }
            self.items = items
        }

        /// The file with a name, if the archive has one.
        func item(named name: String) -> Item? {
            items.first { $0.name == name }
        }

        /// Unpacks one file.
        func data(for item: Item) throws -> Data {
            guard !item.isEncrypted, item.size <= ZipReader.sizeLimit else { throw ZipError.unsupported }
            // The file's bytes follow its own header, whose name and extra field may
            // differ in length from the directory's copy.
            let count = bytes.count
            guard item.header + 30 <= count, Self.u32(bytes, item.header) == 0x0403_4B50 else { throw ZipError.notAnArchive }
            let start = item.header + 30 + Self.u16(bytes, item.header + 26) + Self.u16(bytes, item.header + 28)
            guard start + item.packed <= count else { throw ZipError.notAnArchive }
            let body = bytes.subdata(in: (bytes.startIndex + start)..<(bytes.startIndex + start + item.packed))
            switch item.method {
            case 0: return body
            case 8: return try ZipReader.inflate(body, size: item.size)
            default: throw ZipError.unsupported
            }
        }

        private static func u16(_ data: Data, _ at: Int) -> Int {
            Int(data[data.startIndex + at]) | Int(data[data.startIndex + at + 1]) << 8
        }

        private static func u32(_ data: Data, _ at: Int) -> Int {
            u16(data, at) | u16(data, at + 2) << 16
        }
    }

    /// Unpacks a raw deflate stream of a known unpacked size.
    private static func inflate(_ packed: Data, size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var unpacked = [UInt8](repeating: 0, count: size)
        let written = packed.withUnsafeBytes { source in
            compression_decode_buffer(
                &unpacked, size, source.bindMemory(to: UInt8.self).baseAddress!, packed.count, nil, COMPRESSION_ZLIB)
        }
        guard written == size else { throw ZipError.corrupt }
        return Data(unpacked)
    }
}
