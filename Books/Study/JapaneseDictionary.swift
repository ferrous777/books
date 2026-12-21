import LanguageKit
import Foundation
import SQLite3

/// A word as the dictionary has it.
struct DictionaryWord: Equatable, Sendable {
    /// The dictionary form that was found, as written: 食べる, or in kana when the word
    /// was looked up in kana.
    var term: String
    /// How the dictionary form is read, in kana. Empty when `term` is already kana.
    var reading: String
    /// What it means, commonest sense first.
    var meanings: [String]
    /// What kind of word it is, in the dictionary's words: "Ichidan verb, transitive verb".
    var partOfSpeech: String
}

/// A kanji as the dictionary has it.
struct KanjiDetail: Equatable, Sendable {
    struct Word: Equatable, Sendable {
        var word: String
        var reading: String
        var meaning: String
    }

    var literal: String
    var meanings: [String]
    /// Readings taken from Chinese, in katakana.
    var onReadings: [String]
    /// Native readings, in hiragana, with a dot before the kana written after the kanji.
    var kunReadings: [String]
    /// The school year it is taught in: 1 to 6 for primary school, 8 for secondary
    /// school, 9 and 10 for kanji allowed in names.
    var grade: Int?
    var strokes: Int?
    /// Its level in the Japanese Language Proficiency Test as it was until 2010: 4, the
    /// first learned, to 1.
    var jlpt: Int?
    /// Common words written with it, commonest first.
    var commonWords: [Word]
}

/// The Japanese dictionary bundled with the app: words from JMdict and kanji from
/// KANJIDIC2, as built by `tools/dictionary` with `--app`. Opened read-only.
///
/// Study mode's word and kanji notes come from here, so they are there whether or not
/// Apple Intelligence is, and LanguageKit's teacher is given the same meanings to prefer over
/// its own.
final class JapaneseDictionary: DictionaryLookup, @unchecked Sendable {
    enum Failure: Error, Equatable {
        /// The database is not in the app.
        case missing
        /// The database is there and could not be read.
        case unreadable(String)
    }

    /// The name of the database in the app's bundle.
    static let resourceName = "dictionary"

    /// The app's dictionary, opened once and shared.
    static let bundled: Result<JapaneseDictionary, Failure> = {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "sqlite") else {
            return .failure(.missing)
        }
        return Result { try JapaneseDictionary(url: url) }.mapError { $0 as? Failure ?? .unreadable(String(describing: $0)) }
    }()

    private let database: OpaquePointer
    /// SQLite is used from one thread at a time.
    private let lock = NSLock()
    /// What each part-of-speech code means, from the dictionary's own list.
    private let tags: [String: String]

    /// The credit the dictionaries' licence asks the app to show.
    let attribution: String

    init(url: URL) throws {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.missing }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "could not open"
            sqlite3_close(handle)
            throw Failure.unreadable(message)
        }
        var credit = ""
        var codes: [String: String] = [:]
        do {
            try Self.rows(in: handle, "SELECT value FROM meta WHERE key = 'attribution'", []) { credit = $0.text(0) }
            try Self.rows(in: handle, "SELECT code, description FROM tags", []) { codes[$0.text(0)] = $0.text(1) }
            // The tables study mode reads, so a wrong or damaged file is found out now.
            for table in ["forms", "senses", "entries", "kanji", "kanji_words"] {
                try Self.rows(in: handle, "SELECT 1 FROM \(table) LIMIT 1", []) { _ in }
            }
        } catch {
            sqlite3_close(handle)
            throw error
        }
        guard !credit.isEmpty else {
            sqlite3_close(handle)
            throw Failure.unreadable("no attribution")
        }
        database = handle
        tags = codes
        attribution = credit
    }

    deinit {
        sqlite3_close(database)
    }

    // MARK: - Words

    /// The entries written or read as `form`, the likeliest first.
    ///
    /// A word in kanji is rarely ambiguous. A word in kana often is: は is a particle, and
    /// also how 歯, 葉 and 刃 are read. Text writes those in kanji, so for kana the words
    /// usually written in kana come first, then the commonest.
    /// - Parameter kinds: When given, only entries of these kinds of word, as the start of
    ///   a JMdict part-of-speech code: "v1", "v5k", "adj-i".
    func entries(for form: String, kinds: [String] = [], limit: Int = 3) -> [DictionaryWord] {
        lock.withLock {
            guard !form.isEmpty else { return [] }
            let isKana = form.unicodeScalars.allSatisfy { (0x3041...0x30FF).contains($0.value) }
            struct Candidate {
                let entry: Int64
                let rank: Int
                /// Where the form comes among the entry's forms: 0 for its main one.
                let position: Int
                var senses: [Sense] = []
                var kanaFirst = false
            }
            var candidates: [Candidate] = []
            var seen = Set<Int64>()
            try? Self.rows(in: database, """
                SELECT f.entry_id, e.rank, f.position FROM forms f JOIN entries e ON e.id = f.entry_id
                WHERE f.text = ?1 ORDER BY e.rank, f.common DESC, f.position, f.entry_id LIMIT 40
                """, [form]) { row in
                if seen.insert(row.int(0)).inserted {
                    candidates.append(Candidate(entry: row.int(0), rank: Int(row.int(1)), position: Int(row.int(2))))
                }
            }
            for index in candidates.indices {
                let senses = senses(of: candidates[index].entry, form: form)
                candidates[index].senses = senses
                guard isKana, let first = senses.first else { continue }
                let hasKanji = (try? Self.exists(in: database, "SELECT 1 FROM forms WHERE entry_id = ?1 AND kind = 'kanji' LIMIT 1", [candidates[index].entry])) ?? true
                candidates[index].kanaFirst = !hasKanji || first.misc.contains("uk")
            }
            if !kinds.isEmpty {
                candidates.removeAll { candidate in
                    !candidate.senses.contains { $0.pos.contains { code in kinds.contains { code.hasPrefix($0) } } }
                }
            }
            candidates.removeAll { $0.senses.isEmpty }
            // Stable, so the database's own order (commonest first) breaks ties.
            let ordered = candidates.enumerated().sorted { a, b in
                if a.element.kanaFirst != b.element.kanaFirst { return a.element.kanaFirst }
                // For a word in kana, an entry it is the main form of comes before one it
                // is a variant of: て the particle before って, which may be said て.
                if isKana, a.element.kanaFirst, (a.element.position == 0) != (b.element.position == 0) {
                    return a.element.position == 0
                }
                if a.element.rank != b.element.rank { return a.element.rank < b.element.rank }
                guard isKana else { return a.offset < b.offset }
                // Among kana words as common as each other, the one with more senses is the
                // everyday one: いる as 居る, to be, before 要る, to be needed.
                if a.element.senses.count != b.element.senses.count {
                    return a.element.senses.count > b.element.senses.count
                }
                return a.offset < b.offset
            }.map(\.element)

            return ordered.prefix(limit).map { candidate in
                let reading = isKana ? "" : reading(of: candidate.entry, writtenAs: form)
                let first = candidate.senses[0]
                var meanings = Array(first.glosses.prefix(3))
                if candidate.senses.count > 1, let second = candidate.senses[1].glosses.first, !meanings.contains(second) {
                    meanings.append(second)
                }
                let kinds = first.pos.prefix(2).map { tags[$0] ?? $0 }
                return DictionaryWord(term: form, reading: reading, meanings: meanings, partOfSpeech: kinds.joined(separator: ", "))
            }
        }
    }

    /// The dictionary's entry for a word as it stands in a sentence, which may be
    /// conjugated: 食べ in 食べました is found as 食べる.
    ///
    /// Apple's NaturalLanguage framework splits the words but gives no dictionary forms
    /// for Japanese, so they are worked out here: each ending a verb or adjective can
    /// take is put back to its dictionary ending, and the result kept only if the
    /// dictionary has it as a word of the right kind.
    /// - Parameter next: The word that follows directly, if any. An ending such as た or
    ///   ます after it says the word is conjugated, which settles し as する and not 死.
    func word(_ surface: String, next: String? = nil) -> DictionaryWord? {
        let exact = entries(for: surface, limit: 1).first
        let conjugated = next.map { Deinflector.marksConjugation($0, after: surface) } ?? false
        if let exact, !conjugated { return exact }
        for candidate in Deinflector.candidates(for: surface) {
            if let found = entries(for: candidate.form, kinds: candidate.kinds, limit: 1).first { return found }
        }
        return exact
    }

    func hints(for words: [String]) -> [DictionaryHint] {
        var seen = Set<String>()
        return words.compactMap { word in
            guard let found = self.word(word), seen.insert(found.term).inserted else { return nil }
            return DictionaryHint(term: found.term, reading: found.reading, meanings: Array(found.meanings.prefix(3)))
        }
    }

    private struct Sense {
        var pos: [String]
        var misc: [String]
        var glosses: [String]
    }

    /// An entry's senses that apply to one of its forms. Not locked: called with the lock held.
    private func senses(of entry: Int64, form: String) -> [Sense] {
        var senses: [Sense] = []
        try? Self.rows(in: database, """
            SELECT pos, misc, glosses, only_kanji, only_reading FROM senses WHERE entry_id = ?1 ORDER BY position
            """, [entry]) { row in
            let only = row.list(3) + row.list(4)
            guard only.isEmpty || only.contains(form) else { return }
            senses.append(Sense(pos: row.list(0), misc: row.list(1), glosses: row.list(2)))
        }
        return senses
    }

    /// How a written form of an entry is read: its first reading that applies to the form.
    private func reading(of entry: Int64, writtenAs form: String) -> String {
        var reading = ""
        try? Self.rows(in: database, """
            SELECT text, applies_to FROM forms WHERE entry_id = ?1 AND kind = 'reading' ORDER BY position
            """, [entry]) { row in
            guard reading.isEmpty else { return }
            let applies = row.list(1)
            if applies.isEmpty || applies.contains(form) { reading = row.text(0) }
        }
        return reading == form ? "" : reading
    }

    // MARK: - Kanji

    /// What the dictionary says of a kanji, with the commonest words written with it.
    func kanji(_ literal: String, wordLimit: Int = 3) -> KanjiDetail? {
        lock.withLock {
            var detail: KanjiDetail?
            try? Self.rows(in: database, """
                SELECT grade, strokes, jlpt, onyomi, kunyomi, meanings FROM kanji WHERE literal = ?1
                """, [literal]) { row in
                detail = KanjiDetail(
                    literal: literal, meanings: row.list(5), onReadings: row.list(3), kunReadings: row.list(4),
                    grade: row.optionalInt(0), strokes: row.optionalInt(1), jlpt: row.optionalInt(2), commonWords: [])
            }
            guard detail != nil else { return nil }
            var words: [(entry: Int64, word: String)] = []
            try? Self.rows(in: database, """
                SELECT entry_id, word FROM kanji_words WHERE literal = ?1 ORDER BY position LIMIT ?2
                """, [literal, Int64(wordLimit)]) { row in
                words.append((row.int(0), row.text(1)))
            }
            detail?.commonWords = words.map { item in
                KanjiDetail.Word(
                    word: item.word, reading: reading(of: item.entry, writtenAs: item.word),
                    meaning: senses(of: item.entry, form: item.word).first?.glosses.prefix(2).joined(separator: "; ") ?? "")
            }
            return detail
        }
    }

    // MARK: - SQLite

    private struct Row {
        let statement: OpaquePointer

        func text(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }

        func int(_ column: Int32) -> Int64 {
            sqlite3_column_int64(statement, column)
        }

        func optionalInt(_ column: Int32) -> Int? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, column))
        }

        /// A column that holds a list as JSON, as the builder writes them.
        func list(_ column: Int32) -> [String] {
            let text = text(column)
            guard text.count > 2 else { return [] }
            return (try? JSONDecoder().decode([String].self, from: Data(text.utf8))) ?? []
        }
    }

    /// Runs a query with text and whole-number arguments, and hands over each row.
    private static func rows(in database: OpaquePointer, _ sql: String, _ arguments: [Any], _ body: (Row) -> Void) throws {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure.unreadable(String(cString: sqlite3_errmsg(database)))
        }
        defer { sqlite3_finalize(statement) }
        // SQLite copies the text, so it need not outlive the call.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, argument) in arguments.enumerated() {
            let position = Int32(index + 1)
            switch argument {
            case let text as String: sqlite3_bind_text(statement, position, text, -1, transient)
            case let number as Int64: sqlite3_bind_int64(statement, position, number)
            default: sqlite3_bind_null(statement, position)
            }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: body(Row(statement: statement))
            case SQLITE_DONE: return
            default: throw Failure.unreadable(String(cString: sqlite3_errmsg(database)))
            }
        }
    }

    private static func exists(in database: OpaquePointer, _ sql: String, _ arguments: [Any]) throws -> Bool {
        var found = false
        try rows(in: database, sql, arguments) { _ in found = true }
        return found
    }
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

/// Puts a conjugated Japanese word back to the forms it could be a conjugation of.
/// The candidates are guesses from the word's ending alone; the dictionary decides.
enum Deinflector {
    struct Candidate: Equatable {
        /// A dictionary form the word could come from.
        let form: String
        /// The kinds of word the form must be for the guess to stand, as the start of a
        /// JMdict part-of-speech code.
        let kinds: [String]
    }

    /// Whole stems of the irregular words.
    private static let irregular: [String: [Candidate]] = [
        "し": [Candidate(form: "する", kinds: ["vs-i"])],
        "さ": [Candidate(form: "する", kinds: ["vs-i"])],
        "せ": [Candidate(form: "する", kinds: ["vs-i"])],
        "しよ": [Candidate(form: "する", kinds: ["vs-i"])],
        "来": [Candidate(form: "来る", kinds: ["vk"])],
        "き": [Candidate(form: "くる", kinds: ["vk"])],
        "こ": [Candidate(form: "くる", kinds: ["vk"])],
        "だっ": [Candidate(form: "だ", kinds: ["cop"])],
        "だろ": [Candidate(form: "だ", kinds: ["cop"])],
        "でし": [Candidate(form: "です", kinds: ["cop"])],
        "でしょ": [Candidate(form: "です", kinds: ["cop"])],
        "まし": [Candidate(form: "ます", kinds: ["aux"])],
        "ませ": [Candidate(form: "ます", kinds: ["aux"])],
        "ましょ": [Candidate(form: "ます", kinds: ["aux"])],
        "なかっ": [Candidate(form: "ない", kinds: ["aux", "adj-i"])],
        "なく": [Candidate(form: "ない", kinds: ["aux", "adj-i"])],
        "なけれ": [Candidate(form: "ない", kinds: ["aux", "adj-i"])],
        "たかっ": [Candidate(form: "たい", kinds: ["aux"])],
        "たく": [Candidate(form: "たい", kinds: ["aux"])],
        "よかっ": [Candidate(form: "よい", kinds: ["adj-i"])],
        "よく": [Candidate(form: "よい", kinds: ["adj-i"])]
    ]

    /// Each ending a stem can have, the dictionary endings it may stand for, and the kind
    /// of word that takes it.
    private static let endings: [(ending: String, replacements: [(String, String)])] = [
        // Adjectives: 高く, 高かった, 高ければ.
        ("かっ", [("い", "adj-i")]), ("けれ", [("い", "adj-i")]), ("く", [("い", "adj-i")]),
        // Five-row verbs before て and た, where the stem's last sound changes.
        // 行く is the one verb in く that takes っ, and 行った is far more often it than 行う.
        ("っ", [("く", "v5k-s"), ("う", "v5u"), ("つ", "v5t"), ("る", "v5r")]),
        ("ん", [("む", "v5m"), ("ぶ", "v5b"), ("ぬ", "v5n")]),
        ("い", [("く", "v5k"), ("ぐ", "v5g"), ("う", "v5u")]),
        // Their other stems: 書き, 書か, 書け, 書こ.
        ("き", [("く", "v5k")]), ("ぎ", [("ぐ", "v5g")]), ("し", [("す", "v5s")]), ("ち", [("つ", "v5t")]),
        ("に", [("ぬ", "v5n")]), ("び", [("ぶ", "v5b")]), ("み", [("む", "v5m")]), ("り", [("る", "v5r")]),
        ("か", [("く", "v5k")]), ("が", [("ぐ", "v5g")]), ("さ", [("す", "v5s")]), ("た", [("つ", "v5t")]),
        ("な", [("ぬ", "v5n")]), ("ば", [("ぶ", "v5b")]), ("ま", [("む", "v5m")]), ("ら", [("る", "v5r")]),
        ("わ", [("う", "v5u")]),
        ("け", [("く", "v5k")]), ("げ", [("ぐ", "v5g")]), ("せ", [("す", "v5s")]), ("て", [("つ", "v5t")]),
        ("ね", [("ぬ", "v5n")]), ("べ", [("ぶ", "v5b")]), ("め", [("む", "v5m")]), ("れ", [("る", "v5r")]),
        ("え", [("う", "v5u")]),
        ("こ", [("く", "v5k")]), ("ご", [("ぐ", "v5g")]), ("そ", [("す", "v5s")]), ("と", [("つ", "v5t")]),
        ("の", [("ぬ", "v5n")]), ("ぼ", [("ぶ", "v5b")]), ("も", [("む", "v5m")]), ("ろ", [("る", "v5r")]),
        ("お", [("う", "v5u")])
    ]

    /// The dictionary forms a word could be a conjugation of, likeliest first.
    static func candidates(for surface: String) -> [Candidate] {
        var candidates = irregular[surface] ?? []
        // One-row verbs drop る and add nothing: 食べ, 見.
        candidates.append(Candidate(form: surface + "る", kinds: ["v1"]))
        for (ending, replacements) in endings where surface.count > ending.count && surface.hasSuffix(ending) {
            let stem = surface.dropLast(ending.count)
            for (replacement, kind) in replacements {
                candidates.append(Candidate(form: stem + replacement, kinds: [kind]))
            }
        }
        return candidates
    }

    /// Words that follow only a conjugated word.
    private static let followers: Set<String> = [
        "た", "て", "ます", "まし", "ませ", "ましょ", "ない", "なかっ", "なく", "なけれ", "ぬ", "ず", "れる", "れ",
        "られる", "られ", "せる", "させる", "させ", "ば", "う", "よう", "たい", "たく", "たかっ", "ながら", "たり", "たら",
        "ちゃ", "なさい", "そう"
    ]

    /// True when the word after `surface` shows that `surface` is conjugated.
    static func marksConjugation(_ next: String, after surface: String) -> Bool {
        if followers.contains(next) { return true }
        // で and だ are the voiced て and た after 読ん and 泳い; elsewhere they are a
        // particle and the copula.
        if next == "で" || next == "だ" { return surface.hasSuffix("ん") || surface.hasSuffix("い") }
        return false
    }
}
