import Foundation
import LanguageKit
import LanguageKitDictionary

extension JapaneseDictionary {
    /// The app's dictionary, `Books/Resources/dictionary.sqlite`, opened once and shared.
    /// Study mode's word and kanji notes come from it, so they are there whether or not
    /// Apple Intelligence is.
    static let shared: Result<JapaneseDictionary, Failure> = JapaneseDictionary.bundled()
}

/// The dictionary's meanings for LanguageKit's teacher, which asks for them a word at a time,
/// without the sentence. A word alone is often ambiguous: し is する conjugated, a particle,
/// and how 死 is read. Study mode has already settled each word of the sentence being
/// taught, with its neighbours to go by, so the teacher is given those same entries, and
/// the model's notes agree with the dictionary's shown beside them.
final class SentenceHints: DictionaryLookup, @unchecked Sendable {
    private let dictionary: JapaneseDictionary
    private let lock = NSLock()
    private var chosen: [String: DictionaryWord] = [:]

    init(dictionary: JapaneseDictionary) {
        self.dictionary = dictionary
    }

    /// Sets the sentence about to be taught.
    func use(_ gloss: SentenceGloss?) {
        var chosen: [String: DictionaryWord] = [:]
        for word in gloss?.words ?? [] {
            if let entry = word.entry, chosen[word.surface] == nil { chosen[word.surface] = entry }
        }
        lock.withLock { self.chosen = chosen }
    }

    func hints(for words: [String]) -> [DictionaryHint] {
        let chosen = lock.withLock { self.chosen }
        var seen = Set<String>()
        return words.compactMap { word in
            guard let found = chosen[word] ?? dictionary.word(word), seen.insert(found.term).inserted else { return nil }
            return DictionaryHint(term: found.term, reading: found.reading, meanings: Array(found.meanings.prefix(3)))
        }
    }
}
