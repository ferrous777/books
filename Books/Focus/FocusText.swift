import Foundation

/// A word and where it sits in the book, as a UTF-16 range.
struct FocusWord: Equatable, Sendable {
    let text: String
    let range: Range<Int>
}

/// The text side of focus mode: splitting a book into words and deciding how long
/// each flash stays up.
enum FocusText {
    /// Every word of a book in a language, with its place in the text. Japanese has no
    /// spaces, so its words are found with the system's word breaker; in other languages
    /// a word is a run of characters between spaces.
    static func words(in text: String, language: String?) -> [FocusWord] {
        JapaneseText.isJapanese(code: language) ? JapaneseText.words(in: text) : words(in: text)
    }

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

    /// The word at a text offset in a book in a language, or the next word when the offset
    /// falls between words. In Japanese a word is one the system's word breaker finds,
    /// without its punctuation.
    static func wordRange(at offset: Int, in text: String, language: String?) -> Range<Int>? {
        guard JapaneseText.isJapanese(code: language) else { return wordRange(at: offset, in: text) }
        return JapaneseText.wordRange(at: offset, in: text as NSString)
    }

    /// The word at a text offset, or the next one when the offset falls between words.
    /// `nil` past the last word. Agrees with `words(in:)` without splitting the whole book,
    /// except in Japanese and Chinese, which have no spaces: there the word is found with the
    /// system's word breaker, so a tap marks one word rather than a whole run of text.
    static func wordRange(at offset: Int, in text: String) -> Range<Int>? {
        let string = text as NSString
        let length = string.length
        if offset >= 0, offset < length, isCJK(string.character(at: offset)),
           let word = cjkWordRange(at: offset, in: string) {
            return word
        }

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

    /// Han, kana and the CJK punctuation block: scripts written without spaces.
    static func isCJK(_ unit: unichar) -> Bool {
        switch unit {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F,
             0xD840...0xD87F: // surrogates leading CJK Extensions B and later
            true
        default:
            false
        }
    }

    /// The word around `offset` in text without spaces, found in a window around it so the
    /// whole book is never tokenized.
    static func cjkWordRange(at offset: Int, in string: NSString) -> Range<Int>? {
        let window = NSRange(location: max(0, offset - 64), length: min(string.length, offset + 64) - max(0, offset - 64))
        let tokenizer = CFStringTokenizerCreate(nil, string as CFString, CFRange(location: window.location, length: window.length),
                                                kCFStringTokenizerUnitWordBoundary, Locale(identifier: "ja") as CFLocale)
        CFStringTokenizerGoToTokenAtIndex(tokenizer, offset)
        let token = CFStringTokenizerGetCurrentTokenRange(tokenizer)
        guard token.location != kCFNotFound, token.length > 0, token.location <= offset,
              offset < token.location + token.length else { return nil }
        return token.location..<(token.location + token.length)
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

    /// How many Japanese characters are read in the time of one English word. Reading
    /// speeds in Japanese are counted in characters; a word of English comes to about two.
    static let japaneseCharactersPerWord = 2

    /// How long a flash stays on screen in a book in a language. Japanese words run from
    /// one character to many, so there the time follows the characters shown: at 300 words
    /// a minute, 600 characters a minute, with a little more at 、 and at a sentence's end.
    static func duration(for words: [FocusWord], wordsPerMinute: Int, language: String?) -> Duration {
        guard JapaneseText.isJapanese(code: language) else { return duration(for: words, wordsPerMinute: wordsPerMinute) }
        let base = 60.0 / Double(max(wordsPerMinute, 1))
        let characters = words.map { readingLength(of: $0.text) }.reduce(0, +)
        // A single kana still needs long enough to be seen.
        var seconds = base * max(Double(characters) / Double(japaneseCharactersPerWord), 0.6)
        for word in words {
            guard let last = word.text.trimmingCharacters(in: closingMarks).last else { continue }
            if "。！？!?".contains(last) {
                seconds += base * 1.2
            } else if "、，；：…―".contains(last) {
                seconds += base * 0.5
            }
        }
        return .seconds(seconds)
    }

    /// The characters of a word that are read: its letters and digits, not its punctuation.
    static func readingLength(of word: String) -> Int {
        word.reduce(0) { $0 + ($1.isLetter || $1.isNumber ? 1 : 0) }
    }

    /// Quotation marks and brackets that close after a sentence's last mark.
    static let closingMarks = CharacterSet(charactersIn: "\"'”’)]」』）〕］｝〉》】")

    /// True when a word ends a sentence, in any language the app reads.
    static func endsSentence(_ word: String) -> Bool {
        guard let last = word.trimmingCharacters(in: closingMarks).last else { return false }
        return ".!?。！？".contains(last)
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
