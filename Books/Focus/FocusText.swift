import Foundation

/// A word and where it sits in the book, as a UTF-16 range.
struct FocusWord: Equatable, Sendable {
    let text: String
    let range: Range<Int>
}

/// The text side of focus mode: splitting a book into words and deciding how long
/// each flash stays up.
enum FocusText {
    /// Every run of non-space characters, with its place in the text. Punctuation stays
    /// attached to its word, as it reads on a page.
    static func words(in text: String) -> [FocusWord] {
        let string = text as NSString
        var words: [FocusWord] = []
        var start: Int?
        let length = string.length

        func isSpace(_ unit: unichar) -> Bool {
            guard let scalar = Unicode.Scalar(unit) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }

        for index in 0..<length {
            if isSpace(string.character(at: index)) {
                if let begin = start {
                    words.append(FocusWord(
                        text: string.substring(with: NSRange(location: begin, length: index - begin)),
                        range: begin..<index))
                    start = nil
                }
            } else if start == nil {
                start = index
            }
        }
        if let begin = start {
            words.append(FocusWord(
                text: string.substring(with: NSRange(location: begin, length: length - begin)),
                range: begin..<length))
        }
        return words
    }

    /// The index of the first word at or after a text offset.
    static func wordIndex(at offset: Int, in words: [FocusWord]) -> Int {
        guard !words.isEmpty else { return 0 }
        return words.firstIndex { $0.range.upperBound > offset } ?? words.count - 1
    }

    /// The word at a text offset, or the next one when the offset falls between words.
    /// `nil` past the last word. Agrees with `words(in:)` without splitting the whole book.
    static func wordRange(at offset: Int, in text: String) -> Range<Int>? {
        let string = text as NSString
        let length = string.length

        func isSpace(_ index: Int) -> Bool {
            guard let scalar = Unicode.Scalar(string.character(at: index)) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(scalar)
        }

        var start = min(max(offset, 0), length)
        while start < length, isSpace(start) {
            start += 1
        }
        guard start < length else { return nil }
        while start > 0, !isSpace(start - 1) {
            start -= 1
        }
        var end = start
        while end < length, !isSpace(end) {
            end += 1
        }
        return start..<end
    }

    /// The letter the eye should rest on: a little left of centre, further in for longer
    /// words. Counts letters only, so opening quotes do not shift it.
    static func focusLetterIndex(in word: String) -> Int {
        let characters = Array(word)
        let letters = characters.indices.filter { characters[$0].isLetter || characters[$0].isNumber }
        guard !letters.isEmpty else { return 0 }
        let pivot: Int = switch letters.count {
        case ...1: 0
        case 2...5: 1
        case 6...9: 2
        case 10...13: 3
        default: 4
        }
        return letters[pivot]
    }

    /// How long a flash of words stays on screen. Sentence ends and commas get a breath,
    /// and long words a little more time, so the pace feels even.
    static func duration(for words: [FocusWord], wordsPerMinute: Int) -> Duration {
        let base = 60.0 / Double(max(wordsPerMinute, 1))
        var seconds = base * Double(max(words.count, 1))
        // Every word counts: a phrase can run across a comma or a sentence end.
        for word in words {
            guard let last = word.text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”’)]")).last else { continue }
            if ".!?".contains(last) {
                seconds += base * 1.2
            } else if ",;:—".contains(last) {
                seconds += base * 0.5
            }
        }
        if let longest = words.map(\.text.count).max(), longest > 8 {
            seconds += base * 0.3
        }
        return .seconds(seconds)
    }
}
