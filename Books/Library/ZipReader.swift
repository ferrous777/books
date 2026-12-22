import Compression
import Foundation

/// Reads the files in a zip archive held in memory. Aozora Bunko publishes its catalogue
/// and every text as a small zip. Only what those need is handled: files stored as they
/// are or deflated, with no encryption and no zip64.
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
    /// - Parameter isWanted: Given a file's name, says whether to unpack it. Files it
    ///   turns down are skipped unread, such as the pictures in an EPUB.
    static func entries(in archive: Data, where isWanted: (String) -> Bool = { _ in true }) throws -> [Entry] {
        let bytes = [UInt8](archive)
        func u16(_ at: Int) -> Int { Int(bytes[at]) | Int(bytes[at + 1]) << 8 }
        func u32(_ at: Int) -> Int { u16(at) | u16(at + 2) << 16 }

        // The directory is found from the record at the archive's end, which may be
        // followed by a comment.
        guard bytes.count >= 22 else { throw ZipError.notAnArchive }
        var end = bytes.count - 22
        let earliest = max(0, bytes.count - 22 - 0xFFFF)
        while end >= earliest, u32(end) != 0x0605_4B50 { end -= 1 }
        guard end >= earliest else { throw ZipError.notAnArchive }
        let count = u16(end + 10)
        var cursor = u32(end + 16)

        var entries: [Entry] = []
        for _ in 0..<count {
            guard cursor + 46 <= bytes.count, u32(cursor) == 0x0201_4B50 else { throw ZipError.notAnArchive }
            let flags = u16(cursor + 8)
            let method = u16(cursor + 10)
            let packed = u32(cursor + 20)
            let size = u32(cursor + 24)
            let nameLength = u16(cursor + 28)
            let extraLength = u16(cursor + 30)
            let commentLength = u16(cursor + 32)
            let header = u32(cursor + 42)
            guard cursor + 46 + nameLength <= bytes.count else { throw ZipError.notAnArchive }
            let nameBytes = Data(bytes[(cursor + 46)..<(cursor + 46 + nameLength)])
            // Bit 11 marks a UTF-8 name; older archives from Japan use Shift_JIS.
            let name = (flags & 0x800 != 0 ? String(data: nameBytes, encoding: .utf8) : nil)
                ?? String(data: nameBytes, encoding: .shiftJIS)
                ?? String(decoding: nameBytes, as: UTF8.self)
            cursor += 46 + nameLength + extraLength + commentLength

            guard !name.hasSuffix("/"), isWanted(name) else { continue }
            guard flags & 0x1 == 0, size <= sizeLimit else { throw ZipError.unsupported }
            // The file's bytes follow its own header, whose name and extra field may
            // differ in length from the directory's copy.
            guard header + 30 <= bytes.count, u32(header) == 0x0403_4B50 else { throw ZipError.notAnArchive }
            let start = header + 30 + u16(header + 26) + u16(header + 28)
            guard start + packed <= bytes.count else { throw ZipError.notAnArchive }
            let body = bytes[start..<(start + packed)]
            switch method {
            case 0:
                entries.append(Entry(name: name, data: Data(body)))
            case 8:
                entries.append(Entry(name: name, data: try inflate(Array(body), size: size)))
            default:
                throw ZipError.unsupported
            }
        }
        return entries
    }

    /// Unpacks a raw deflate stream of a known unpacked size.
    private static func inflate(_ packed: [UInt8], size: Int) throws -> Data {
        guard size > 0 else { return Data() }
        var unpacked = [UInt8](repeating: 0, count: size)
        let written = compression_decode_buffer(&unpacked, size, packed, packed.count, nil, COMPRESSION_ZLIB)
        guard written == size else { throw ZipError.corrupt }
        return Data(unpacked)
    }
}
