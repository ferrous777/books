import Foundation

/// A place the reader marked in a book: a highlighted passage, with or without a note, or
/// a bookmark. It is kept as a position in the text, as the reading position is, so it
/// lands on the same words whatever the page size, and on every device.
struct Mark: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case highlight
        case bookmark
    }

    let id: String
    let bookID: String
    let kind: Kind
    /// Where it starts, as a UTF-16 offset into the book's text.
    var start: Int
    /// How much text it covers, in UTF-16 units. Zero for a bookmark, which marks a place.
    var length: Int
    /// What the reader wrote about a highlight. `nil` when there is no note.
    var note: String?
    let createdAt: Date
    /// When this mark last changed. The later change wins when two devices disagree.
    var updatedAt: Date
    /// True once removed. The record stays for a while so the removal reaches other devices.
    var isDeleted = false

    var range: Range<Int> { start..<(start + length) }

    /// The longest note kept, in characters. Marks sync through iCloud's key-value store,
    /// which holds one megabyte in all.
    static let noteLimit = 1_000

    /// A note as it is saved: trimmed, cut to the limit, and `nil` when nothing is left.
    static func cleaned(note: String?) -> String? {
        guard let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(noteLimit))
    }
}

/// The text side of marks: which sentence a highlight covers, and what a mark's row shows.
enum MarkText {
    /// The sentence that holds a text offset, which is what a highlight covers. Only the
    /// paragraph around the offset is split into sentences. `nil` where there is no
    /// sentence: past the end of the book, or in the gap between paragraphs.
    @MainActor
    static func sentence(at offset: Int, in text: String, language: String?) -> Range<Int>? {
        let string = text as NSString
        guard offset >= 0, offset < string.length else { return nil }
        let before = string.range(of: "\n\n", options: .backwards, range: NSRange(location: 0, length: offset))
        let start = before.location == NSNotFound ? 0 : before.location + before.length
        let after = string.range(of: "\n\n", range: NSRange(location: offset, length: string.length - offset))
        let end = after.location == NSNotFound ? string.length : after.location
        guard start < end else { return nil }
        return ReadAloudModel.sentences(in: text, range: start..<end, language: language)
            .first { $0.contains(offset) }
    }

    /// How much of the book a row in the list of marks quotes.
    static let excerptLength = 140

    /// The words a mark sits on, on one line, for its row in the list: a highlight's own
    /// text, or the text that follows a bookmark. Cut short with an ellipsis when long.
    static func excerpt(for mark: Mark, in text: String) -> String {
        let string = text as NSString
        let start = min(max(mark.start, 0), string.length)
        let wanted = mark.kind == .highlight ? mark.length : excerptLength
        var end = min(start + min(wanted, excerptLength), string.length)
        guard start < end else { return "" }
        // Never cut a character in half.
        if end < string.length { end = string.rangeOfComposedCharacterSequence(at: end).location }
        let quoted = flattened(string.substring(with: NSRange(location: start, length: max(end - start, 0))))
        let isCut = mark.kind == .bookmark ? end < string.length : end < min(start + mark.length, string.length)
        return isCut ? quoted + "…" : quoted
    }

    /// Text on one line with single spaces.
    static func flattened(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}
