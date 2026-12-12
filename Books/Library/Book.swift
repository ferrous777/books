import Foundation

/// Where a book's text can be downloaded from.
enum TextSource: Codable, Hashable, Sendable {
    /// Project Gutenberg, by ebook number. Proofread text, so preferred.
    case gutenberg(String)
    /// The Internet Archive, by item identifier. Scanned text.
    case internetArchive(String)

    var url: URL? {
        switch self {
        case .gutenberg(let id):
            // The file itself. The shorter /ebooks/<id>.txt.utf-8 link redirects to plain http,
            // which App Transport Security refuses.
            URL(string: "https://www.gutenberg.org/cache/epub/\(id)/pg\(id).txt")
        case .internetArchive(let id):
            URL(string: "https://archive.org/download/\(id)/\(id)_djvu.txt")
        }
    }

    var name: String {
        switch self {
        case .gutenberg: "Project Gutenberg"
        case .internetArchive: "Internet Archive"
        }
    }
}

/// A public-domain book found in the catalog, not yet in the library.
struct CatalogEntry: Identifiable, Hashable, Sendable {
    /// Open Library work id, such as `OL66554W`.
    let id: String
    let title: String
    let author: String
    let year: Int?
    let coverID: Int?
    /// Places to get the text, best first.
    let sources: [TextSource]
    /// Every author, for narrowing a search by one of them.
    var authors: [String] = []
    var subjects: [String] = []
    /// Three-letter MARC language codes, such as `eng`.
    var languages: [String] = []
    /// People who have the book on their Open Library reading log.
    var readers: Int?
    var averageRating: Double?
    var ratingCount: Int?
    var editionCount: Int?
}

/// A book in the library. This record is what syncs between devices; the text itself
/// is downloaded again on each device from `source`.
struct Book: Codable, Identifiable, Hashable, Sendable {
    let id: String
    var title: String
    var author: String
    var year: Int?
    var coverID: Int?
    var source: TextSource
    var addedAt: Date
    /// Where the reader is, as a UTF-16 offset into the text. Independent of page layout,
    /// so a place saved on iPhone opens at the same words on iPad.
    var position: Int = 0
    /// Length of the text in UTF-16 units.
    var length: Int = 0
    /// When this record last changed. The later record wins when two devices disagree.
    var updatedAt: Date
    /// True once removed. The record stays so the removal reaches other devices.
    var isDeleted = false

    /// How far through the book the reader is, from 0 to 1.
    var progress: Double {
        guard length > 0 else { return 0 }
        return min(max(Double(position) / Double(length), 0), 1)
    }

    var coverURL: URL? {
        coverID.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg") }
    }
}
