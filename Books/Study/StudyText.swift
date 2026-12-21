import Foundation

/// The text side of study mode: finding the sentence at a place in a book, and the ones
/// either side of it. Sentences are found a paragraph at a time, so opening study mode
/// never splits the whole book into sentences.
@MainActor
struct StudyText {
    let text: String
    /// The book's language as a BCP 47 code, which decides how sentences are found.
    let language: String?
    /// The UTF-16 range of each paragraph.
    let paragraphs: [Range<Int>]

    init(_ text: String, language: String? = nil) {
        self.text = text
        self.language = language
        paragraphs = ReadAloudModel.paragraphs(in: text)
    }

    /// The sentence that holds a text offset, or the next one when the offset falls between
    /// sentences. `nil` past the last sentence.
    func sentence(at offset: Int) -> Range<Int>? {
        guard var index = paragraphs.firstIndex(where: { $0.upperBound > offset }) else { return nil }
        while index < paragraphs.count {
            if let found = sentences(inParagraph: index).first(where: { $0.upperBound > offset }) {
                return found
            }
            index += 1
        }
        return nil
    }

    /// The sentence after one, or `nil` after the last in the book.
    func sentence(after sentence: Range<Int>) -> Range<Int>? {
        self.sentence(at: sentence.upperBound)
    }

    /// The sentence before one, or `nil` before the first in the book.
    func sentence(before sentence: Range<Int>) -> Range<Int>? {
        guard var index = paragraphs.lastIndex(where: { $0.lowerBound <= sentence.lowerBound }) else { return nil }
        while index >= 0 {
            if let found = sentences(inParagraph: index).last(where: { $0.upperBound <= sentence.lowerBound }) {
                return found
            }
            index -= 1
        }
        return nil
    }

    func string(in range: Range<Int>) -> String {
        (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
    }

    /// How much of the book either side of a sentence is handed to the teacher. LanguageKit
    /// cuts it down to what a lesson's request carries (`SentenceTeacher.contextLength`);
    /// this only keeps a whole book from being copied for each sentence.
    static let surroundingsLength = 2_000

    /// The text just before and just after a sentence, for the teacher to settle its meaning
    /// with. Either is empty at the start or the end of the book.
    func surroundings(of sentence: Range<Int>) -> (before: String, after: String) {
        let string = text as NSString
        let start = string.rangeOfComposedCharacterSequence(at: max(sentence.lowerBound - Self.surroundingsLength, 0)).location
        let limit = min(sentence.upperBound + Self.surroundingsLength, string.length)
        let end = limit < string.length ? string.rangeOfComposedCharacterSequence(at: limit).location : limit
        return (
            string.substring(with: NSRange(location: start, length: sentence.lowerBound - start)),
            string.substring(with: NSRange(location: sentence.upperBound, length: end - sentence.upperBound))
        )
    }

    /// Text on one line with single spaces, so a paragraph break does not read as part of it.
    nonisolated static func flattened(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func sentences(inParagraph index: Int) -> [Range<Int>] {
        ReadAloudModel.sentences(in: text, range: paragraphs[index], language: language)
    }
}
