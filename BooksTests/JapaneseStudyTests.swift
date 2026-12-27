import AIKit
import LanguageKit
import LanguageKitDictionary
import Foundation
import SpeechKit
import SpeechKitPlayback
import SwiftUI
import Testing
@testable import Books

/// Lets queued speech events and finished tasks reach the model.
@MainActor
private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// The dictionary bundled in the app: the real database, built from JMdict and KANJIDIC2.
@MainActor
struct JapaneseDictionaryTests {
    let dictionary: JapaneseDictionary

    init() throws {
        dictionary = try JapaneseDictionary.shared.get()
    }

    @Test func theDatabaseIsInTheAppAndCarriesItsCredit() throws {
        let url = try #require(Bundle.main.url(forResource: "dictionary", withExtension: "sqlite"), "the dictionary is in the app's bundle")
        let size = try #require(try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
        #expect(size > 50_000_000, "the whole dictionary, not a pointer to it: \(size) bytes")
        #expect(dictionary.attribution.contains("JMdict") && dictionary.attribution.contains("KANJIDIC2"))
        #expect(dictionary.attribution.contains("Electronic Dictionary Research and Development Group"))
        #expect(dictionary.attribution.contains("https://www.edrdg.org/edrdg/licence.html"))
        #expect(CreditsView.attribution(from: .success(dictionary)) == dictionary.attribution)
        #expect(CreditsView.fallbackAttribution == dictionary.attribution, "the credit shown without the file is the same")
    }

    @Test func looksUpADictionaryForm() throws {
        let eat = try #require(dictionary.entries(for: "食べる").first)
        #expect(eat == DictionaryWord(term: "食べる", reading: "たべる", meanings: eat.meanings, partOfSpeech: "Ichidan verb, transitive verb"))
        #expect(eat.meanings.first == "to eat")
        let cat = try #require(dictionary.entries(for: "猫").first)
        #expect(cat.reading == "ねこ" && cat.meanings.first?.hasPrefix("cat") == true)
        #expect(cat.partOfSpeech.hasPrefix("noun"))
        // In kana: found by its reading, with no reading to add.
        let kana = try #require(dictionary.entries(for: "たべる").first)
        #expect(kana.term == "たべる" && kana.reading.isEmpty && kana.meanings.first == "to eat")
        #expect(dictionary.entries(for: "ぬるぽっぽ").isEmpty)
        #expect(dictionary.entries(for: "").isEmpty)
    }

    @Test func aWordInKanaIsTheOneWrittenInKana() throws {
        // は is how 歯, 葉, 刃 and 派 are read, and each is as common as the particle.
        #expect(dictionary.word("は")?.meanings.first == "indicates sentence topic")
        #expect(dictionary.word("は")?.partOfSpeech == "particle")
        #expect(dictionary.word("た")?.partOfSpeech.hasPrefix("auxiliary verb") == true, "not 田, a rice field")
        #expect(dictionary.word("いる")?.meanings.first == "to be (of animate objects)", "居る before 要る and 入る")
        #expect(dictionary.word("ある")?.meanings.first?.hasPrefix("to be") == true)
        #expect(dictionary.word("まだ")?.meanings.contains("still") == true)
    }

    @Test func findsTheDictionaryFormOfAConjugatedWord() throws {
        func form(_ surface: String, _ next: String? = nil) -> String? {
            dictionary.word(surface, next: next)?.term
        }
        // One-row verbs: 食べ|まし|た, 見|た.
        #expect(form("食べ", "まし") == "食べる")
        #expect(form("見", "た") == "見る")
        // Five-row verbs, with the sound changes before て and た.
        #expect(form("云っ", "た") == "云う")
        #expect(form("読ん", "で") == "読む")
        #expect(form("書い", "た") == "書く")
        #expect(form("泳い", "だ") == "泳ぐ")
        #expect(form("行っ", "た") == "行く")
        #expect(form("待て") == "待つ")
        #expect(form("書か", "ない") == "書く")
        #expect(form("話し", "ます") == "話す")
        // Adjectives.
        #expect(form("高く", "なかっ") == "高い")
        #expect(form("高かっ", "た") == "高い")
        // The irregular ones, which only what follows gives away.
        #expect(form("し", "た") == "する")
        #expect(form("来", "た") == "来る")
        #expect(form("まし", "た") == "ます")
        #expect(form("なかっ", "た") == "ない")
        // Words already in their dictionary form, and words that only look conjugated.
        #expect(form("ある") == "ある")
        #expect(form("無い") == "無い")
        #expect(form("猫", "で") == "猫", "で after a noun is a particle")
        #expect(form("それ", "は") == "それ", "not 剃る, to shave")
        #expect(form("名前") == "名前")
        #expect(form("ニャーニャー") != nil)
        #expect(form("ぬるぽっぽ") == nil)

        #expect(Deinflector.candidates(for: "読ん").map(\.form) == ["読んる", "読む", "読ぶ", "読ぬ"])
        #expect(Deinflector.marksConjugation("た", after: "書い") && !Deinflector.marksConjugation("で", after: "猫"))
    }

    @Test func theTeacherIsGivenTheWordsAsTheSentenceSettlesThem() {
        // Alone, し is the particle and い a rush; in 泣いていた and した they are いる and する.
        let alone = dictionary.hints(for: ["し", "い"])
        #expect(alone.map(\.term) == ["し", "い"])
        let hints = SentenceHints(dictionary: dictionary)
        hints.use(SentenceGloss.make(for: "じめじめした所で泣いていた。", dictionary: dictionary))
        let settled = hints.hints(for: ["じめじめ", "し", "た", "所", "で", "泣い", "て", "い"])
        #expect(settled.map(\.term) == ["じめじめ", "する", "た", "所", "で", "泣く", "て", "いる"])
        #expect(settled.first { $0.term == "て" }?.meanings.first == "and", "the particle, not って")
        #expect(settled.first { $0.term == "で" }?.meanings == ["at", "in", "by"] || settled.first { $0.term == "で" }?.meanings.first == "at")
        // A word that is not in the sentence is looked up on its own.
        #expect(hints.hints(for: ["猫"]).first?.reading == "ねこ")
        hints.use(nil)
        #expect(hints.hints(for: ["し"]).map(\.term) == ["し"])
    }

    @Test func givesLanguageKitsTeacherTheDictionarysMeanings() {
        let hints = dictionary.hints(for: ["吾輩", "は", "猫", "で", "ある", "食べ", "食べる", "ぬるぽっぽ"])
        #expect(hints.map(\.term) == ["吾輩", "は", "猫", "で", "ある", "食べる"], "a conjugated word and its dictionary form are one hint; an unknown word none")
        #expect(hints[0] == DictionaryHint(term: "吾輩", reading: "わがはい", meanings: hints[0].meanings))
        #expect(hints[0].meanings.first?.contains("I") == true)
        #expect(hints[2].meanings.first?.hasPrefix("cat") == true)
        #expect(hints.allSatisfy { !$0.meanings.isEmpty && $0.meanings.count <= 3 })
    }

    @Test func explainsAKanjiFromTheDictionary() throws {
        let cat = try #require(dictionary.kanji("猫"))
        #expect(cat.meanings == ["cat"])
        #expect(cat.onReadings == ["ビョウ"] && cat.kunReadings == ["ねこ"])
        #expect(cat.grade == 8 && cat.strokes == 11 && cat.jlpt == 2)
        #expect(cat.commonWords.map(\.word) == ["猫", "猫舌", "猫背"])
        #expect(cat.commonWords[0] == KanjiDetail.Word(word: "猫", reading: "ねこ", meaning: cat.commonWords[0].meaning))
        #expect(cat.commonWords[0].meaning.hasPrefix("cat"))
        #expect(cat.commonWords[1].reading == "ねこじた")
        #expect(LessonView.facts(about: cat) == "Taught in secondary school · 11 strokes · JLPT level 2 of the old four")
        #expect(LessonView.line(for: cat.commonWords[0]).hasPrefix("猫 (ねこ): cat"))

        let food = try #require(dictionary.kanji("食", wordLimit: 5))
        #expect(food.grade == 2 && food.strokes == 9)
        #expect(food.onReadings.contains("ショク") && food.kunReadings.contains("た.べる"))
        #expect(food.commonWords.count == 5)
        #expect(LessonView.facts(about: food)?.hasPrefix("Taught in year 2 · 9 strokes") == true)

        // A rare kanji: what the dictionary has, and nothing made up for the rest.
        let rare = try #require(dictionary.kanji("犍"))
        #expect(rare.grade == nil && rare.jlpt == nil && rare.strokes == 13)
        #expect(rare.commonWords.isEmpty)
        #expect(LessonView.facts(about: rare) == "13 strokes")
        #expect(dictionary.kanji("あ") == nil)
        #expect(dictionary.kanji("A") == nil)
    }

    @Test func tellsWhereAKanjiComesFrom() throws {
        let work = try #require(dictionary.kanji("働"))
        let facts = KanjiHistoryView.facts(about: work)
        #expect(facts.map(\.title) == ["Radical", "Parts", "Use"])
        #expect(facts[0].detail == "人 man (no. 9)")
        #expect(facts[1].detail.hasPrefix("亻 (人, person) + 動 (move"))
        let origin = try #require(work.origins.first)
        #expect(KanjiHistoryView.title(for: origin, of: work) == "Origin")
        #expect(KanjiHistoryView.explanation(of: origin) == "One part for meaning, one for sound · Made in Japan")

        // A simplified kanji is explained by the form it had. 芸 is also an old Chinese
        // character for a herb, which is not where Japan's 芸 comes from.
        let art = try #require(dictionary.kanji("芸"))
        #expect(art.olderForms == ["藝"] && art.origins.map(\.character) == ["藝"])
        #expect(KanjiHistoryView.title(for: art.origins[0], of: art) == "Origin of 藝")
        #expect(try #require(dictionary.kanji("弁")).olderForms.count == 3)

        // A guess is told as one, and parts that leave strokes out are not listed.
        let learn = try #require(dictionary.kanji("学"))
        #expect(KanjiHistoryView.explanation(of: learn.origins[0]) == "Possibly: one part for meaning, one for sound")
        #expect(try #require(dictionary.kanji("今")).components.isEmpty)

        // Nothing is made up for a kanji the sources say nothing of.
        let bare = KanjiDetail(literal: "〇", meanings: [], onReadings: [], kunReadings: [], grade: nil, strokes: nil, jlpt: nil, commonWords: [])
        #expect(!KanjiHistoryView.hasContent(for: bare))
    }

    /// The notes are drawn by a new view when the lesson arrives; what was open stays open.
    @Test func anOpenOriginStaysOpenWhenTheLessonArrives() {
        let gloss = SentenceGloss.make(for: "働く。", dictionary: dictionary)
        let lesson = SentenceLesson(translation: "", words: [], characters: [], grammar: [])
        func height(_ lesson: SentenceLesson?, open: Set<String>) -> CGFloat {
            let view = LessonView(lesson: lesson, language: .japanese, gloss: gloss, openKanji: .constant(open))
            return UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 390, height: 10_000)).height
        }
        let closed = height(nil, open: [])
        #expect(height(nil, open: ["働"]) > closed + 100)
        #expect(height(lesson, open: ["働"]) == height(nil, open: ["働"]))
        #expect(height(nil, open: ["学"]) == closed, "another kanji's section is not this one's")
    }

    @Test func mostEverydayKanjiHaveAnOrigin() {
        let everyday = "日一国人年大十二本中長出三時行見月分後前生五間上東四今金九入学高円子外八六下来気小七山話女北午百書先名川千水半男西電校語土木聞食車何南万毎白天母火右読友左休父雨"
        let without = everyday.filter { dictionary.kanji(String($0))?.origins.isEmpty != false }
        #expect(without.count <= 4, "without an origin: \(without)")
    }

    @Test func glossesEveryWordAndKanjiOfASentence() {
        let gloss = SentenceGloss.make(for: "吾輩は猫である。名前はまだ無い。", dictionary: dictionary)
        #expect(gloss.words.map(\.surface) == ["吾輩", "は", "猫", "で", "ある", "名前", "まだ", "無い"], "は comes twice and is listed once")
        #expect(gloss.words.map(\.reading) == ["わがはい", "", "ねこ", "", "", "なまえ", "", "ない"])
        #expect(gloss.words.allSatisfy { $0.entry != nil })
        #expect(gloss.words[2].entry?.meanings.first?.hasPrefix("cat") == true)
        #expect(gloss.kanji.map(\.literal) == ["吾", "輩", "猫", "名", "前", "無"])
        #expect(gloss.kanji.allSatisfy { !$0.meanings.isEmpty })

        // Conjugated words are found by their dictionary forms, and read as they stand.
        let past = SentenceGloss.make(for: "本を読んで、ご飯を食べました。", dictionary: dictionary)
        #expect(past.words.map(\.surface) == ["本", "を", "読ん", "で", "ご飯", "食べ", "まし", "た"])
        #expect(past.words.map { $0.entry?.term } == ["本", "を", "読む", "で", "ご飯", "食べる", "ます", "た"])
        #expect(past.words.first { $0.surface == "読ん" }?.reading == "よん")
        #expect(past.words.first { $0.surface == "食べ" }?.reading == "たべ")
        #expect(past.kanji.map(\.literal) == ["本", "読", "飯", "食"])

        // A name the dictionary lacks is still listed, without an entry.
        let name = SentenceGloss.make(for: "犍陀多は笑った。", dictionary: dictionary)
        #expect(name.words.contains { $0.entry == nil })
        #expect(name.words.last?.entry?.term == "た")
        #expect(SentenceGloss.make(for: "", dictionary: dictionary) == SentenceGloss(words: [], kanji: []))
        #expect(SentenceGloss.make(for: "１２３。", dictionary: dictionary).words.isEmpty)
    }

    @Test func saysSoWhenTheDatabaseIsMissingOrIsNotADatabase() throws {
        let folder = URL.temporaryDirectory.appending(path: "BooksTests-dictionary-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(throws: JapaneseDictionary.Failure.missing) { try JapaneseDictionary(url: folder.appending(path: "none.sqlite")) }

        // A Git LFS pointer in place of the file, as a clone without git-lfs leaves.
        let pointer = folder.appending(path: "dictionary.sqlite")
        try Data("version https://git-lfs.github.com/spec/v1\noid sha256:0000\nsize 71491584\n".utf8).write(to: pointer)
        do {
            _ = try JapaneseDictionary(url: pointer)
            Issue.record("a pointer file opened as a dictionary")
        } catch JapaneseDictionary.Failure.unreadable {
            // As it should: the file is there and is not a database.
        }
        #expect(!StudyMessage.detail(for: .missing).isEmpty && !StudyMessage.detail(for: .unreadable("x")).isEmpty)
        #expect(CreditsView.attribution(from: .failure(.missing)) == CreditsView.fallbackAttribution)
    }

    @Test func mergesTheModelsNotesIntoTheDictionarysWords() {
        let gloss = SentenceGloss.make(for: "猫を見た。", dictionary: dictionary)
        #expect(gloss.words.map(\.surface) == ["猫", "を", "見", "た"])
        let lesson = SentenceLesson(
            translation: "I saw a cat.",
            words: [
                WordNote(surface: "猫", dictionaryForm: "猫", reading: "ねこ", meaning: "cat", partOfSpeech: "noun", conjugation: ""),
                WordNote(surface: "見た", dictionaryForm: "見る", reading: "みた", meaning: "saw", partOfSpeech: "verb", conjugation: "Past tense of 見る."),
                WordNote(surface: "昨日", dictionaryForm: "昨日", reading: "きのう", meaning: "yesterday", partOfSpeech: "noun", conjugation: "")
            ],
            characters: [
                CharacterNote(character: "猫", meanings: ["dog"], onReadings: [], kunReadings: [], commonWords: []),
                CharacterNote(character: "〆", meanings: ["closing mark"], onReadings: [], kunReadings: ["しめ"], commonWords: [])
            ],
            grammar: [])
        let merged = LessonView.rows(for: gloss, lesson: lesson)
        #expect(merged.rows.map(\.heading) == ["猫 (ねこ)", "を", "見 (み), from 見る (みる)", "た"])
        // The dictionary's meaning is shown; the model's is added only where it says more.
        #expect(merged.rows[0].meanings.first?.hasPrefix("cat") == true)
        #expect(merged.rows[0].inContext == "cat", "the model's own words are kept beside the dictionary's")
        // The model is given the dictionary's meanings and often hands them back; those
        // are not shown twice.
        #expect(LessonView.repeats("to see; to look", ["to see", "to look", "to watch"]))
        #expect(LessonView.repeats("", ["to see"]))
        #expect(!LessonView.repeats("saw", ["to see"]))
        #expect(merged.rows[2].meanings.first == "to see")
        #expect(merged.rows[2].inContext == "saw", "matched by its dictionary form")
        #expect(merged.rows[2].conjugation == "Past tense of 見る.")
        #expect(merged.rows[2].partOfSpeech == "Ichidan verb, transitive verb")
        // A note of the model's on a word the dictionary's list lacks is kept and shown.
        #expect(merged.others.map(\.surface) == ["昨日"])
        // The dictionary's kanji are the ones shown; the model's note on 猫 is not.
        #expect(LessonView.charactersOutsideDictionary(gloss: gloss, lesson: lesson).map(\.character) == ["〆"])

        // A second note on a word listed once, saying the same again, is not shown again.
        var twice = lesson
        twice.words.append(lesson.words[0])
        #expect(LessonView.rows(for: gloss, lesson: twice).others.map(\.surface) == ["昨日"])

        // Without a lesson, the dictionary's words alone.
        let alone = LessonView.rows(for: gloss, lesson: nil)
        #expect(alone.rows.map(\.heading) == merged.rows.map(\.heading))
        #expect(alone.rows.allSatisfy { $0.inContext.isEmpty && $0.conjugation.isEmpty } && alone.others.isEmpty)
    }
}

/// Study mode with a Japanese book, a silent voice, and Apple Intelligence turned off:
/// what the dictionary gives without the model.
@MainActor
struct JapaneseStudyModelTests {
    static let text = "　吾輩は猫である。名前はまだ無い。\n\n　どこで生れたかとんと見当がつかぬ。「おい。」と云った。"
    static let bookID = "aozora-000789"

    let engine = SilentEngine()
    let speaker: Speaker
    let store = LessonStore(directory: URL.temporaryDirectory.appending(path: "BooksTests-lessons-\(UUID().uuidString)"))

    init() {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        speaker = Speaker(
            preferences: VoicePreferences(defaults: defaults),
            catalog: VoiceCatalog(systemVoices: ReadAloudTests.NoVoices(), neuralVoices: []),
            systemEngine: engine, neuralEngine: engine, audioSession: UnmanagedAudioSession())
    }

    private func model(dictionary: Result<JapaneseDictionary, JapaneseDictionary.Failure> = JapaneseDictionary.shared) -> StudyModel {
        StudyModel(
            bookID: Self.bookID, speaker: speaker, store: store,
            teacher: { SentenceTeacher(language: $0, client: AIClient(cache: nil, availability: { .unavailable(.notEnabled) })) },
            dictionary: dictionary)
    }

    @Test func teachesAJapaneseBookSentenceBySentenceInAJapaneseVoice() async {
        let model = model()
        model.load(text: Self.text, at: 0, language: "ja")
        await settle()
        #expect(model.isLanguageSupported)
        #expect(model.language == .japanese)
        #expect(model.languageCode == "ja")
        #expect(model.sentenceText == "吾輩は猫である。")
        #expect(engine.spoken.map(\.text) == ["吾輩は猫である。"])
        #expect(engine.spoken.first?.language == "ja")
        #expect(model.dictionaryProblem == nil)

        model.next()
        #expect(model.sentenceText == "名前はまだ無い。")
        model.next()
        #expect(model.sentenceText == "どこで生れたかとんと見当がつかぬ。", "across the paragraph break")
        model.next()
        #expect(model.sentenceText == "「おい。」と云った。", "a quotation inside a sentence does not end it")
        model.next()
        #expect(model.isAtEnd)
        model.previous()
        model.previous()
        #expect(model.sentenceText == "どこで生れたかとんと見当がつかぬ。")
        #expect(model.offset == (Self.text as NSString).range(of: "どこで").location)
        model.close()
    }

    @Test func theDictionarysNotesAreThereWithoutAppleIntelligence() async throws {
        let model = model()
        model.load(text: Self.text, at: 0)
        #expect(model.languageCode == "ja", "recognised from the text when the source does not say")
        engine.finish()
        await settle()
        #expect(model.hasHeard)
        #expect(model.explanation == .unavailable(.notEnabled), "the model's lesson is not there")

        let gloss = try #require(model.gloss)
        #expect(gloss.words.map(\.surface) == ["吾輩", "は", "猫", "で", "ある"])
        #expect(gloss.words[0].entry?.reading == "わがはい")
        #expect(gloss.kanji.map(\.literal) == ["吾", "輩", "猫"])
        #expect(gloss.kanji[2].meanings == ["cat"])

        // Each sentence has its own.
        model.next()
        #expect(model.gloss?.words.map(\.surface) == ["名前", "は", "まだ", "無い"])
        // Past the end there is nothing to gloss.
        model.next()
        model.next()
        model.next()
        #expect(model.isAtEnd && model.gloss == nil)
        model.close()
    }

    @Test func aSavedJapaneseLessonShowsWithTheDictionarysNotes() async throws {
        let lesson = SentenceLesson(
            translation: "I am a cat.",
            words: [WordNote(surface: "吾輩", dictionaryForm: "吾輩", reading: "わがはい", meaning: "I (pompous)", partOfSpeech: "pronoun", conjugation: "")],
            characters: [],
            grammar: [GrammarNote(pattern: "〜である", explanation: "The written copula.")])
        try store.save(lesson, bookID: Self.bookID, sentence: "吾輩は猫である。", language: .japanese)
        let model = model()
        model.load(text: Self.text, at: 0, language: "ja")
        #expect(model.explanation == .ready(lesson))
        #expect(model.gloss != nil)
        // Kept apart from an English lesson on the same words.
        #expect(store.lesson(bookID: Self.bookID, sentence: "吾輩は猫である。", language: .english) == nil)
        model.close()
    }

    @Test func saysSoWhenTheDictionaryIsMissingAndStillTeaches() async {
        let model = model(dictionary: .failure(.missing))
        model.load(text: Self.text, at: 0, language: "ja")
        await settle()
        #expect(model.isLanguageSupported)
        #expect(model.dictionaryProblem == .missing)
        #expect(model.gloss == nil)
        #expect(model.sentenceText == "吾輩は猫である。")
        #expect(engine.spoken.map(\.text) == ["吾輩は猫である。"], "the sentence is still read")
        model.close()

        // An English book has no use for the dictionary, and no complaint about it.
        let english = self.model(dictionary: .failure(.missing))
        english.load(text: "It was the best of times. It was the worst of times.", at: 0)
        #expect(english.language == .english && english.dictionaryProblem == nil && english.gloss == nil)
        english.close()
    }

    @Test func theModelIsShownLessOfTheSurroundingTextInJapanese() {
        let long = String(repeating: "吾輩は猫である。", count: 100)
        let study = StudyText(long, language: "ja")
        let sentence = study.sentence(at: 400)!
        let (before, after) = study.surroundings(of: sentence)
        let text = study.string(in: sentence)
        let context = SentenceTeacher.context(of: text, before: before, after: after, language: .japanese)!
        #expect(context.utf16.count <= SentenceTeacher.contextLength(for: .japanese) * 2 + sentence.count + 4)
        #expect(context.contains("[吾輩は猫である。]"))
        #expect(SentenceTeacher.context(of: text, before: before, after: after, language: .english)!.utf16.count > context.utf16.count)
        // One client serves both languages; the Japanese lesson is given longer to arrive.
        #expect(StudyLanguage.lessonTimeout(for: .japanese) > StudyLanguage.lessonTimeout(for: .english))
        #expect(StudyLanguage.teacher(for: .japanese, dictionary: nil).language == .japanese)
    }
}
