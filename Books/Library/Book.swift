import Foundation

/// Where a book's text can be downloaded from.
enum TextSource: Codable, Hashable, Sendable {
    /// Project Gutenberg, by ebook number. Proofread text, so preferred.
    case gutenberg(String)
    /// The Internet Archive, by item identifier. Scanned text.
    case internetArchive(String)
    /// Aozora Bunko, by the path of the work's zipped text file on aozora.gr.jp, such as
    /// `cards/000879/files/92_ruby_164.zip`. Proofread Japanese text with furigana.
    case aozora(String)
    /// A file of the reader's own, by its name. There is nowhere to download it from: the
    /// text is on the devices the file was opened on, and nowhere else.
    case file(String)

    var url: URL? {
        switch self {
        case .gutenberg(let id):
            // The file itself. The shorter /ebooks/<id>.txt.utf-8 link redirects to plain http,
            // which App Transport Security refuses.
            URL(string: "https://www.gutenberg.org/cache/epub/\(id)/pg\(id).txt")
        case .internetArchive(let id):
            URL(string: "https://archive.org/download/\(id)/\(id)_djvu.txt")
        case .aozora(let path):
            URL(string: "https://www.aozora.gr.jp/\(path)")
        case .file:
            nil
        }
    }

    /// True for a book opened from a file, whose text cannot be downloaded.
    var isFile: Bool {
        if case .file = self { return true }
        return false
    }

    var name: String {
        switch self {
        case .gutenberg: "Project Gutenberg"
        case .internetArchive: "Internet Archive"
        case .aozora: "Aozora Bunko"
        case .file: "Your file"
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
    /// More to tell editions apart by, shown under the author: for an Aozora Bunko work,
    /// the author's name in Latin letters and which spelling the edition uses.
    var detail: String?

    /// Where the text comes from, for the reader choosing between results.
    var sourceName: String? { sources.first?.name }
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
    /// The language the book is written in, as a BCP 47 code, where its source says.
    /// `nil` for books whose language is worked out from the text.
    var language: String?

    /// How far through the book the reader is, from 0 to 1.
    var progress: Double {
        guard length > 0 else { return 0 }
        return min(max(Double(position) / Double(length), 0), 1)
    }

    var coverURL: URL? {
        coverID.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg") }
    }
}
