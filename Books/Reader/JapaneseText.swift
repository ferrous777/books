import Foundation
import NaturalLanguage

/// Finding words and sentences in Japanese, which is written without spaces. Words come
/// from Apple's NaturalLanguage word breaker; sentences are found here, because the
/// system's sentence breaker splits Japanese quotations in the wrong places.
enum JapaneseText {
    /// True for a BCP 47 code that means Japanese, such as "ja" or "ja-JP".
    static func isJapanese(code: String?) -> Bool {
        guard let code = code?.lowercased() else { return false }
        return code == "ja" || code.hasPrefix("ja-") || code.hasPrefix("ja_")
    }

    /// True for kana and kanji.
    static func isJapanese(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3041...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0xFF66...0xFF9F, 0x20000...0x323AF:
            true
        default:
            false
        }
    }

    // MARK: - Words

    /// The words in part of a text, as UTF-16 ranges in the whole text, in order.
    /// Punctuation and spaces are in no word.
    static func tokens(in string: NSString, range: Range<Int>) -> [Range<Int>] {
        guard !range.isEmpty else { return [] }
        let part = string.substring(with: NSRange(location: range.lowerBound, length: range.count))
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = part
        tokenizer.setLanguage(.japanese)
        var tokens: [Range<Int>] = []
        tokenizer.enumerateTokens(in: part.startIndex..<part.endIndex) { token, _ in
            let found = NSRange(token, in: part)
            if found.length > 0 {
                tokens.append((range.lowerBound + found.location)..<(range.lowerBound + found.location + found.length))
            }
            return true
        }
        return tokens
    }

    /// The UTF-16 range of each line of a text that has anything on it.
    static func lines(in string: NSString) -> [Range<Int>] {
        var lines: [Range<Int>] = []
        var start = 0
        let length = string.length
        for index in 0...length where index == length || isNewline(string.character(at: index)) {
            if index > start { lines.append(start..<index) }
            start = index + 1
        }
        return lines
    }

    /// Every word of a text with the punctuation that belongs to it, for showing a word
    /// at a time: closing punctuation stays with the word before it and an opening bracket
    /// with the word after, as they read on a page.
    static func words(in text: String) -> [FocusWord] {
        let string = text as NSString
        var words: [FocusWord] = []
        for line in lines(in: string) {
            for range in phrases(in: string, line: line) {
                words.append(FocusWord(text: string.substring(with: NSRange(location: range.lowerBound, length: range.count)), range: range))
            }
        }
        return words
    }

    /// The words of one line, each widened to take in its punctuation.
    static func phrases(in string: NSString, line: Range<Int>) -> [Range<Int>] {
        let tokens = tokens(in: string, range: line)
        var phrases: [Range<Int>] = []
        // Where the next word starts when punctuation before it belongs to it.
        var pendingStart: Int?
        var previousEnd = line.lowerBound

        /// Shares out the characters between two words.
        func share(gap: Range<Int>, hasNext: Bool) {
            guard !gap.isEmpty else { return }
            // Opening brackets at the end of the gap go with the next word.
            var openers = gap.upperBound
            while openers > gap.lowerBound, isOpener(string.character(at: openers - 1)) { openers -= 1 }
            // What follows the last word directly, up to a space, goes with it.
            var trailing = gap.lowerBound
            while trailing < openers, !isSpace(string.character(at: trailing)) { trailing += 1 }
            if trailing > gap.lowerBound {
                if let last = phrases.indices.last, phrases[last].upperBound == gap.lowerBound {
                    phrases[last] = phrases[last].lowerBound..<trailing
                } else {
                    // Nothing before it on the line: it leads the next word, or stands alone.
                    pendingStart = pendingStart ?? gap.lowerBound
                }
            }
            // Anything after a space, such as a dash before a quotation, leads the next word.
            var rest = trailing
            while rest < openers, isSpace(string.character(at: rest)) { rest += 1 }
            if rest < gap.upperBound {
                pendingStart = pendingStart ?? rest
            }
            if !hasNext, let start = pendingStart {
                var end = gap.upperBound
                while end > start, isSpace(string.character(at: end - 1)) { end -= 1 }
                if end > start { phrases.append(start..<end) }
                pendingStart = nil
            }
        }

        for token in tokens {
            share(gap: previousEnd..<token.lowerBound, hasNext: true)
            phrases.append((pendingStart ?? token.lowerBound)..<token.upperBound)
            pendingStart = nil
            previousEnd = token.upperBound
        }
        share(gap: previousEnd..<line.upperBound, hasNext: false)
        return phrases
    }

    /// The word at a text offset, or the next one when the offset is on punctuation or a
    /// space. `nil` past the last word. Only the lines around the offset are split.
    /// - Parameter preferringPrevious: For a tap: punctuation belongs to the word it
    ///   follows, so a tap on a full stop finds the word before it.
    static func wordRange(at offset: Int, in string: NSString, preferringPrevious: Bool = false) -> Range<Int>? {
        let length = string.length
        var offset = min(max(offset, 0), length)
        var allowPrevious = preferringPrevious
        while offset < length {
            if isNewline(string.character(at: offset)) {
                offset += 1
                allowPrevious = false
                continue
            }
            let line = window(around: offset, in: string)
            let tokens = tokens(in: string, range: line)
            if let found = tokens.first(where: { $0.upperBound > offset }) {
                if found.lowerBound <= offset || !allowPrevious { return found }
                // Between words. Punctuation straight after a word is that word's.
                if let before = tokens.last(where: { $0.upperBound <= offset }),
                   !(before.upperBound..<offset).contains(where: { isSpace(string.character(at: $0)) || isOpener(string.character(at: $0)) }),
                   !isOpener(string.character(at: offset)), !isSpace(string.character(at: offset)) {
                    return before
                }
                return found
            }
            if allowPrevious, let before = tokens.last,
               !(before.upperBound...offset).contains(where: { isSpace(string.character(at: $0)) }) {
                return before
            }
            offset = line.upperBound
            allowPrevious = false
        }
        return nil
    }

    /// The line around an offset, or a stretch of it when the line is very long.
    private static func window(around offset: Int, in string: NSString) -> Range<Int> {
        // Far enough that a paragraph is nearly always taken whole, so a word found here
        // is the word focus mode shows, which splits whole paragraphs.
        let reach = 1500
        var start = offset
        while start > 0, offset - start < reach, !isNewline(string.character(at: start - 1)) { start -= 1 }
        var end = offset
        while end < string.length, end - offset < reach, !isNewline(string.character(at: end)) { end += 1 }
        // Never start or end inside a pair of surrogates.
        start = string.rangeOfComposedCharacterSequence(at: start).location
        if end < string.length { end = string.rangeOfComposedCharacterSequence(at: end).location }
        return start..<max(end, start)
    }

    // MARK: - Sentences

    /// The UTF-16 range of each sentence in part of a text, without the space after it.
    /// A sentence ends at 。, ！ or ？ and takes the closing brackets that follow. A
    /// quotation that ends inside a sentence, as in 「おい。」と云った。, does not end it.
    /// A part with no sentence to find is returned whole.
    static func sentences(in string: NSString, range: Range<Int>) -> [Range<Int>] {
        var sentences: [Range<Int>] = []
        let upper = range.upperBound

        func skippingSpace(from index: Int) -> Int {
            var index = index
            while index < upper, isSpace(string.character(at: index)) { index += 1 }
            return index
        }
        func add(_ start: Int, _ end: Int) {
            var end = end
            while end > start, isSpace(string.character(at: end - 1)) { end -= 1 }
            if end > start { sentences.append(start..<end) }
        }

        var start = skippingSpace(from: range.lowerBound)
        var index = start
        while index < upper {
            let character = string.character(at: index)
            guard isTerminator(character) else {
                index += 1
                continue
            }
            var end = index + 1
            var closedQuote = false
            while end < upper {
                let next = string.character(at: end)
                if isCloser(next) {
                    closedQuote = true
                } else if !isTerminator(next) {
                    break
                }
                end += 1
            }
            // A full stop in Latin text, as in "3.14" or "Mr. Smith", ends nothing unless
            // a space or the end follows.
            if character == 0x2E, end == index + 1, end < upper, !isSpace(string.character(at: end)) {
                index = end
                continue
            }
            if closedQuote, end < upper, !isSpace(string.character(at: end)), !isOpener(string.character(at: end)) {
                index = end
                continue
            }
            add(start, end)
            start = skippingSpace(from: end)
            index = start
        }
        add(start, upper)
        return sentences.isEmpty ? [range] : sentences
    }

    // MARK: - Characters

    private static let terminators: Set<unichar> = Set("。！？!?．.".utf16)
    private static let closers: Set<unichar> = Set("」』）〕］｝〉》】〙〗”’)]\"".utf16)
    private static let openers: Set<unichar> = Set("「『（〔［｛〈《【〘〖“‘([".utf16)

    static func isTerminator(_ character: unichar) -> Bool { terminators.contains(character) }
    static func isCloser(_ character: unichar) -> Bool { closers.contains(character) }
    static func isOpener(_ character: unichar) -> Bool { openers.contains(character) }

    static func isNewline(_ character: unichar) -> Bool {
        character == 0x0A || character == 0x0D || character == 0x2028 || character == 0x2029
    }

    static func isSpace(_ character: unichar) -> Bool {
        Unicode.Scalar(character).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
    }
}
