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

    /// How much text either side of a sentence the model is shown. The on-device model's
    /// window is small, and a little is enough to settle what a word means.
    static let contextLength = 400
    /// Japanese packs more into each character, and its lesson is longer, with every word
    /// and kanji in it, so less of the model's small window can go on what surrounds.
    static let japaneseContextLength = 80

    /// The text around a sentence, with the sentence in square brackets, for the model to
    /// settle its meaning with. `nil` when the sentence is all there is.
    func context(for sentence: Range<Int>) -> String? {
        let string = text as NSString
        let reach = JapaneseText.isJapanese(code: language) ? Self.japaneseContextLength : Self.contextLength
        let start = string.rangeOfComposedCharacterSequence(at: max(sentence.lowerBound - reach, 0)).location
        let limit = min(sentence.upperBound + reach, string.length)
        let end = limit < string.length ? string.rangeOfComposedCharacterSequence(at: limit).location : limit
        let before = Self.flattened(string.substring(with: NSRange(location: start, length: sentence.lowerBound - start)))
        let after = Self.flattened(string.substring(with: NSRange(location: sentence.upperBound, length: end - sentence.upperBound)))
        guard !before.isEmpty || !after.isEmpty else { return nil }
        return [before, "[\(Self.flattened(self.string(in: sentence)))]", after]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// Text on one line with single spaces, so a paragraph break does not read as part of it.
    nonisolated static func flattened(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func sentences(inParagraph index: Int) -> [Range<Int>] {
        ReadAloudModel.sentences(in: text, range: paragraphs[index], language: language)
    }
}
