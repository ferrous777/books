import LanguageKitDictionary
import Foundation

/// What the dictionary says of one sentence: each word and each kanji in it. Made
/// without the model, so it is there on any device.
struct SentenceGloss: Equatable, Sendable {
    struct Word: Equatable, Sendable {
        /// The word as it stands in the sentence.
        var surface: String
        /// How it is read there, in hiragana. Empty for a word already in kana.
        var reading: String
        /// Its dictionary entry, or `nil` for a word the dictionary lacks, such as a name.
        var entry: DictionaryWord?
    }

    var words: [Word]
    var kanji: [KanjiDetail]

    /// Looks up every word and kanji of a sentence. Words are split by NaturalLanguage,
    /// as everywhere in the reader; a word that comes twice is listed once.
    static func make(for sentence: String, dictionary: JapaneseDictionary) -> SentenceGloss {
        let string = sentence as NSString
        let tokens = JapaneseText.tokens(in: string, range: 0..<string.length)
        let readings = readings(in: string)
        var words: [Word] = []
        var seen = Set<String>()
        for (index, token) in tokens.enumerated() {
            let surface = string.substring(with: NSRange(location: token.lowerBound, length: token.count))
            // Numbers and stray marks are not words to look up.
            guard surface.contains(where: \.isLetter) else { continue }
            let following = index + 1 < tokens.count && tokens[index + 1].lowerBound == token.upperBound
                ? string.substring(with: NSRange(location: tokens[index + 1].lowerBound, length: tokens[index + 1].count))
                : nil
            let entry = dictionary.word(surface, next: following)
            guard seen.insert("\(surface)\n\(entry?.term ?? "")").inserted else { continue }
            var reading = ""
            if containsKanji(surface) {
                // The dictionary's reading where the word is in its dictionary form; else
                // the reading the system's word breaker gives it in this sentence.
                reading = entry.flatMap { $0.term == surface ? $0.reading : nil } ?? readings[token] ?? ""
            }
            words.append(Word(surface: surface, reading: reading, entry: entry))
        }
        return SentenceGloss(words: words, kanji: kanji(in: sentence).compactMap { dictionary.kanji(String($0)) })
    }

    /// The distinct kanji of a text, in order of first appearance.
    static func kanji(in text: String) -> [Character] {
        var seen = Set<Character>()
        var found: [Character] = []
        for character in text {
            guard let first = character.unicodeScalars.first, isKanji(first) else { continue }
            let kanji = Character(first)
            if seen.insert(kanji).inserted { found.append(kanji) }
        }
        return found
    }

    static func isKanji(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF, 0x20000...0x323AF: true
        default: false
        }
    }

    static func containsKanji(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isKanji)
    }

    /// How each word of a sentence is read, in hiragana, by the range of the word. The
    /// system's word breaker knows readings in context, which a dictionary cannot: 今日 as
    /// きょう. It gives them in Latin letters, which are put back into kana.
    static func readings(in string: NSString) -> [Range<Int>: String] {
        let tokenizer = CFStringTokenizerCreate(
            nil, string as CFString, CFRange(location: 0, length: string.length),
            kCFStringTokenizerUnitWord, Locale(identifier: "ja") as CFLocale)
        var readings: [Range<Int>: String] = [:]
        while !CFStringTokenizerAdvanceToNextToken(tokenizer).isEmpty {
            let range = CFStringTokenizerGetCurrentTokenRange(tokenizer)
            guard range.location != kCFNotFound, range.length > 0,
                  let latin = CFStringTokenizerCopyCurrentTokenAttribute(tokenizer, kCFStringTokenizerAttributeLatinTranscription) as? String,
                  let kana = latin.applyingTransform(.latinToHiragana, reverse: false),
                  kana.unicodeScalars.allSatisfy({ (0x3041...0x309F).contains($0.value) || $0.value == 0x30FC }) else { continue }
            readings[range.location..<(range.location + range.length)] = kana
        }
        return readings
    }
}
