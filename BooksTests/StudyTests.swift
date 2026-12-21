import AIKit
import LanguageKit
import Foundation
import FoundationModels
import Observation
import SpeechKit
import SpeechKitPlayback
import Testing
@testable import Books

/// Lets queued speech events and finished tasks reach the model.
@MainActor
private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// A folder of its own for each test's saved explanations.
private func temporaryFolder() -> URL {
    URL.temporaryDirectory.appending(path: "BooksTests-lessons-\(UUID().uuidString)")
}

private func substring(_ text: String, _ range: Range<Int>?) -> String? {
    range.map { (text as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
}

private let sampleLesson = SentenceLesson(
    translation: "Everyone agrees a rich unmarried man must be looking for a wife.",
    words: [WordNote(surface: "want", dictionaryForm: "want", reading: "", meaning: "need", partOfSpeech: "noun", conjugation: "An older sense.")],
    characters: [],
    grammar: [GrammarNote(pattern: "that-clause", explanation: "The clause after the comma says what the truth is.")])

@MainActor
struct StudyTextTests {
    static let text = "It was the best of times. It was the worst of times.\n\nMr. Darcy bowed. “Stop!” he cried.\n\nThe end."
    let study = StudyText(StudyTextTests.text)

    private func sentence(_ range: Range<Int>?) -> String? { substring(Self.text, range) }

    @Test func findsTheSentenceThatHoldsAnOffset() {
        #expect(sentence(study.sentence(at: 0)) == "It was the best of times.")
        #expect(sentence(study.sentence(at: 10)) == "It was the best of times.")
        #expect(sentence(study.sentence(at: 30)) == "It was the worst of times.")
        #expect(sentence(study.sentence(at: 25)) == "It was the worst of times.", "the gap after a sentence belongs to the next")
        #expect(sentence(study.sentence(at: 52)) == "Mr. Darcy bowed.", "the gap after a paragraph belongs to the next")
        #expect(study.sentence(at: Self.text.utf16.count) == nil)
        #expect(study.sentence(at: 9999) == nil)
        #expect(StudyText("").sentence(at: 0) == nil)
    }

    @Test func stepsForwardAcrossParagraphsToTheEnd() throws {
        var sentences: [String] = []
        var current = study.sentence(at: 0)
        while let range = current {
            sentences.append(try #require(sentence(range)))
            current = study.sentence(after: range)
        }
        #expect(sentences == [
            "It was the best of times.", "It was the worst of times.",
            "Mr. Darcy bowed.", "“Stop!” he cried.", "The end.",
        ])
    }

    @Test func stepsBackAcrossParagraphsToTheStart() throws {
        let length = Self.text.utf16.count
        var sentences: [String] = []
        var current = study.sentence(before: length..<length)
        while let range = current {
            sentences.append(try #require(sentence(range)))
            current = study.sentence(before: range)
        }
        #expect(sentences == [
            "The end.", "“Stop!” he cried.", "Mr. Darcy bowed.",
            "It was the worst of times.", "It was the best of times.",
        ])
    }

    /// The request's context as the teacher builds it from the text books hands over.
    private func context(in study: StudyText, for sentence: Range<Int>, language: TextLanguage = .english) -> String? {
        let (before, after) = study.surroundings(of: sentence)
        return SentenceTeacher.context(of: study.string(in: sentence), before: before, after: after, language: language)
    }

    @Test func givesTheTextAroundASentenceAsContext() throws {
        let second = try #require(study.sentence(at: 30))
        #expect(study.surroundings(of: second).before == "It was the best of times. ")
        #expect(context(in: study, for: second)
            == "It was the best of times. [It was the worst of times.] Mr. Darcy bowed. “Stop!” he cried. The end.")
        let only = StudyText("Alone.")
        #expect(only.surroundings(of: 0..<6) == ("", ""))
        #expect(context(in: only, for: 0..<6) == nil)

        let long = String(repeating: "Filler words here. ", count: 60) + "Here it is. "
            + String(repeating: "More follows after. ", count: 60)
        let studied = StudyText(long)
        let range = try #require(studied.sentence(at: (long as NSString).range(of: "Here").location))
        let context = try #require(context(in: studied, for: range))
        #expect(context.contains("here. [Here it is.] More"))
        #expect(context.utf16.count <= range.count + 2 * SentenceTeacher.contextLength(for: .english) + 4)
        // books hands over more than a request carries, and never the whole book.
        let around = studied.surroundings(of: range)
        #expect(around.before.utf16.count == range.lowerBound && around.after.utf16.count == long.utf16.count - range.upperBound)
        let book = StudyText(String(repeating: long, count: 4))
        let middle = try #require(book.sentence(at: long.utf16.count * 2))
        let slice = book.surroundings(of: middle)
        #expect(slice.before.utf16.count == StudyText.surroundingsLength && slice.after.utf16.count == StudyText.surroundingsLength)
    }
}

struct LessonStoreTests {
    let folder = temporaryFolder()
    static let sentence = "It is a truth universally acknowledged."

    @Test func aSavedExplanationIsThereAfterARelaunch() throws {
        let saved = try LessonStore(directory: folder).save(sampleLesson, bookID: "OL1W", sentence: Self.sentence, language: .english)
        // A new store on the same folder is what the next launch has.
        let later = LessonStore(directory: folder).lesson(bookID: "OL1W", sentence: Self.sentence, language: .english)
        #expect(later == saved)
        #expect(later?.lesson == sampleLesson)
        #expect(later?.sentence == Self.sentence)
        #expect(later?.language == "en")
        #expect(later?.rejected.isEmpty == true)
    }

    @Test func explanationsAreKeptForEachBookAndSentence() throws {
        let store = LessonStore(directory: folder)
        try store.save(sampleLesson, bookID: "OL1W", sentence: Self.sentence, language: .english)
        #expect(store.lesson(bookID: "OL2W", sentence: Self.sentence, language: .english) == nil)
        #expect(store.lesson(bookID: "OL1W", sentence: "Another sentence.", language: .english) == nil)
        #expect(store.lesson(bookID: "OL1W", sentence: Self.sentence, language: .japanese) == nil)
        #expect(store.lesson(bookID: "OL1W", sentence: Self.sentence, language: .english) != nil)
    }

    @Test func spacingDoesNotChangeWhichSentenceItIs() throws {
        let store = LessonStore(directory: folder)
        try store.save(sampleLesson, bookID: "OL1W", sentence: "It is a truth\nuniversally  acknowledged.", language: .english)
        #expect(store.lesson(bookID: "OL1W", sentence: Self.sentence, language: .english)?.lesson == sampleLesson)
        #expect(LessonStore.key(sentence: "It is.", language: .english) != LessonStore.key(sentence: "It is!", language: .english))
    }

    @Test func aTurnedDownExplanationIsKeptWithTheReadersNote() throws {
        let date = Date(timeIntervalSince1970: 1_000)
        let store = LessonStore(directory: folder, now: { date })
        var better = sampleLesson
        better.translation = "A rich single man is assumed to need a wife."
        try store.save(sampleLesson, bookID: "OL1W", sentence: Self.sentence, language: .english)
        try store.save(better, bookID: "OL1W", sentence: Self.sentence, language: .english, rejectionNote: "Too wordy")

        let saved = try #require(store.lesson(bookID: "OL1W", sentence: Self.sentence, language: .english))
        #expect(saved.lesson == better)
        #expect(saved.rejected == [RejectedLesson(lesson: sampleLesson, note: "Too wordy", rejectedAt: date)])

        // Saving again without turning anything down keeps the history as it is.
        try store.save(sampleLesson, bookID: "OL1W", sentence: Self.sentence, language: .english)
        #expect(store.lesson(bookID: "OL1W", sentence: Self.sentence, language: .english)?.rejected.count == 1)
    }

    @Test func bookIDsMakeSafeFolderNames() {
        #expect(LessonStore.folderName(bookID: "OL66554W") == "OL66554W")
        #expect(LessonStore.folderName(bookID: "../escape") != "../escape")
        #expect(!LessonStore.folderName(bookID: "a/b").contains("/"))
        #expect(!LessonStore.folderName(bookID: "").isEmpty)
    }
}

/// Study mode's own behaviour, with a silent voice. These tests never ask the model for
/// anything: Apple Intelligence is reported as turned off, which is one of the states study
/// mode has to handle, and explanations come from the store, as saved ones do.
@MainActor
struct StudyModelTests {
    static let text = StudyTextTests.text
    static let bookID = "OL1W"

    let engine = SilentEngine()
    let speaker: Speaker
    let store = LessonStore(directory: temporaryFolder())
    let model: StudyModel

    init() {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        speaker = Speaker(
            preferences: VoicePreferences(defaults: defaults),
            catalog: VoiceCatalog(systemVoices: ReadAloudTests.NoVoices(), neuralVoices: []),
            systemEngine: engine, neuralEngine: engine, audioSession: UnmanagedAudioSession())
        model = StudyModel(bookID: Self.bookID, speaker: speaker, store: store, teacher: Self.teacherWithIntelligenceOff)
    }

    /// LanguageKit's real teacher, on a device where Apple Intelligence is turned off.
    static func teacherWithIntelligenceOff(_ language: TextLanguage) -> SentenceTeacher {
        SentenceTeacher(language: language, client: AIClient(cache: nil, availability: { .unavailable(.notEnabled) }))
    }

    @Test func opensAtTheSentenceHoldingTheCursorAndReadsItAloud() async {
        #expect(!model.isLoaded)
        #expect(model.offset == 0)
        model.load(text: Self.text, at: 33)
        await settle()

        #expect(model.isLoaded)
        #expect(model.languageCode == "en")
        #expect(model.isLanguageSupported)
        #expect(model.language == .english)
        #expect(model.sentenceText == "It was the worst of times.")
        #expect(model.sentence == 26..<52)
        #expect(engine.spoken.map(\.text) == ["It was the worst of times."])
        #expect(engine.spoken.first?.language == "en")
        #expect(model.isSpeaking)
        #expect(!model.hasHeard)
        #expect(model.canGoBack)
        #expect(!model.isAtEnd)
        #expect(model.offset == 26)
    }

    @Test func theExplanationWaitsForTheReadingAndThenForTheReader() async throws {
        try store.save(sampleLesson, bookID: Self.bookID, sentence: "It was the best of times.", language: .english)
        model.load(text: Self.text, at: 0)
        await settle()
        #expect(model.explanation == .ready(sampleLesson))
        #expect(!model.hasHeard, "held back while the sentence is read")

        engine.finish()
        await settle()
        #expect(model.hasHeard)
        #expect(!model.isSpeaking)
        // It does not move on by itself.
        #expect(model.sentenceText == "It was the best of times.")
        #expect(engine.spoken.count == 1)

        model.next()
        await settle()
        #expect(model.sentenceText == "It was the worst of times.")
        #expect(engine.spoken.map(\.text) == ["It was the best of times.", "It was the worst of times."])
        #expect(!model.hasHeard)
    }

    @Test func stoppingTheVoiceShowsTheExplanation() async {
        model.load(text: Self.text, at: 0)
        await settle()
        model.stopSpeaking()
        #expect(!model.isSpeaking)
        #expect(!engine.isSpeaking)
        #expect(model.hasHeard)
        await settle()
        #expect(model.hasHeard)
    }

    @Test func readsTheSentenceAgainWhenAsked() async {
        model.load(text: Self.text, at: 0)
        await settle()
        engine.finish()
        await settle()

        model.toggleSpeech()
        await settle()
        #expect(model.isSpeaking)
        #expect(model.hasHeard, "the explanation stays up while the sentence is read again")
        #expect(engine.spoken.map(\.text) == ["It was the best of times.", "It was the best of times."])

        model.toggleSpeech()
        #expect(!model.isSpeaking)
        #expect(!engine.isSpeaking)
    }

    @Test func marksTheWordBeingSpoken() async {
        model.load(text: Self.text, at: 0)
        await settle()
        engine.reachWord(3..<6)
        await settle()
        #expect(model.spokenWord == 3..<6)
        engine.finish()
        await settle()
        #expect(model.spokenWord == nil)
    }

    @Test func goesBackASentenceAndStopsAtTheFirst() async {
        model.load(text: Self.text, at: 55)
        await settle()
        #expect(model.sentenceText == "Mr. Darcy bowed.")

        model.previous()
        await settle()
        #expect(model.sentenceText == "It was the worst of times.")
        #expect(engine.spoken.last?.text == "It was the worst of times.")
        model.previous()
        #expect(model.sentenceText == "It was the best of times.")
        #expect(!model.canGoBack)
        model.previous()
        #expect(model.sentenceText == "It was the best of times.")
        #expect(model.offset == 0)
    }

    @Test func reachesTheEndOfTheBookAndCanComeBack() async {
        let last = (Self.text as NSString).range(of: "The end.").location
        model.load(text: Self.text, at: last)
        await settle()
        #expect(model.sentenceText == "The end.")
        #expect(model.offset == last)

        model.next()
        await settle()
        #expect(model.isAtEnd)
        #expect(model.sentence == nil)
        #expect(model.sentenceText.isEmpty)
        #expect(model.explanation == nil)
        #expect(!model.isSpeaking)
        #expect(!engine.isSpeaking)
        #expect(model.offset == Self.text.utf16.count, "the reader's place is the end of the book")
        model.next()
        #expect(model.isAtEnd)

        #expect(model.canGoBack)
        model.previous()
        #expect(!model.isAtEnd)
        #expect(model.sentenceText == "The end.")
    }

    @Test func aBookOpenedPastItsLastSentenceIsAtTheEnd() async {
        model.load(text: Self.text, at: Self.text.utf16.count)
        await settle()
        #expect(model.isAtEnd)
        #expect(engine.spoken.isEmpty)
    }

    @Test func closingStopsTheVoiceAndKeepsThePlace() async {
        model.load(text: Self.text, at: 0)
        await settle()
        model.next()
        await settle()
        #expect(engine.isSpeaking)

        model.close()
        #expect(!engine.isSpeaking)
        #expect(!model.isSpeaking)
        #expect(speaker.pending.isEmpty)
        #expect(model.offset == 26)
    }

    @Test func aLongSentenceIsSpokenInPiecesAsOneSentence() async {
        // Capitalised, or it would read as the end of the sentence before.
        let long = "Clause number one, " + (2..<60).map { "clause number \($0)," }.joined(separator: " ") + " and so it ends."
        let text = "Short one. \(long)"
        model.load(text: text, at: 11)
        await settle()
        #expect(model.sentenceText == long)
        let pieces = [engine.spoken.map(\.text), speaker.pending.map(\.text)].flatMap { $0 }
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.utf16.count <= ReadAloudModel.defaultPieceLimit })
        #expect(pieces.joined(separator: " ") == long)

        // A word in the second piece is marked where it sits in the whole sentence.
        engine.finish()
        await settle()
        #expect(model.isSpeaking, "the sentence is not over until its last piece is")
        #expect(!model.hasHeard)
        engine.reachWord(0..<6)
        await settle()
        let second = (long as NSString).range(of: pieces[1]).location
        #expect(model.spokenWord == second..<(second + 6))
    }

    @Test func saysSoWhenAppleIntelligenceIsOff() async throws {
        model.load(text: Self.text, at: 0)
        await settle()
        #expect(model.explanation == .unavailable(.notEnabled))
        // The sentence is still read, and the reader can still move through the book.
        #expect(engine.spoken.map(\.text) == ["It was the best of times."])

        model.retry()
        #expect(model.explanation == .loading)
        await settle()
        #expect(model.explanation == .unavailable(.notEnabled))
        model.retryIfUnavailable()
        await settle()
        #expect(model.explanation == .unavailable(.notEnabled))

        // An explanation saved earlier needs no model.
        try store.save(sampleLesson, bookID: Self.bookID, sentence: "It was the worst of times.", language: .english)
        model.next()
        await settle()
        #expect(model.explanation == .ready(sampleLesson))
        model.retry()
        #expect(model.explanation == .ready(sampleLesson), "nothing to try again")
    }

    @Test func aFailedRewriteLeavesTheSavedExplanationInPlace() async throws {
        try store.save(sampleLesson, bookID: Self.bookID, sentence: "It was the best of times.", language: .english)
        model.load(text: Self.text, at: 0)
        await settle()
        model.regenerate(note: "  Too long  ")
        #expect(model.explanation == .loading)
        await settle()
        #expect(model.explanation == .unavailable(.notEnabled))
        let saved = try #require(store.lesson(bookID: Self.bookID, sentence: "It was the best of times.", language: .english))
        #expect(saved.lesson == sampleLesson)
        #expect(saved.rejected.isEmpty)

        // Coming back to the sentence shows what is saved.
        model.next()
        model.previous()
        await settle()
        #expect(model.explanation == .ready(sampleLesson))
    }

    @Test func aBookInAnotherLanguageIsNotTaught() async {
        let korean = String(repeating: "나는 고양이다. 이름은 아직 없다. 어디서 태어났는지 도무지 짐작이 가지 않는다. ", count: 5)
        model.load(text: korean, at: 9)
        await settle()
        #expect(model.isLoaded)
        #expect(model.languageCode == "ko")
        #expect(!model.isLanguageSupported)
        #expect(engine.spoken.isEmpty)
        #expect(model.explanation == nil)
        #expect(!model.isAtEnd)
        #expect(model.offset == 9, "the reader's place is left where it was")
    }

    @Test func aBookInALanguageLanguageKitDoesNotKnowIsNotTakenForEnglish() async {
        let french = String(repeating: "Longtemps, je me suis couché de bonne heure. Parfois, à peine ma bougie éteinte, mes yeux se fermaient si vite que je n’avais pas le temps de me dire : « Je m’endors. » ", count: 4)
        let german = String(repeating: "Als Gregor Samsa eines Morgens aus unruhigen Träumen erwachte, fand er sich in seinem Bett zu einem ungeheueren Ungeziefer verwandelt. ", count: 4)
        #expect(StudyLanguage.code(of: french, near: 0) == "fr")
        #expect(StudyLanguage.code(of: german, near: 50) == "de")
        #expect(StudyLanguage.code(of: Self.text, near: 0) == "en")
        #expect(StudyLanguage.code(of: "", near: 0) == nil)
        #expect(StudyLanguage.teachable(code: "en") == .english)
        #expect(StudyLanguage.teachable(code: "en-GB") == .english)
        #expect(StudyLanguage.teachable(code: "fr") == nil)
        #expect(StudyLanguage.teachable(code: "ja") == .japanese)
        #expect(StudyLanguage.teachable(code: "ja-JP") == .japanese)
        #expect(StudyLanguage.teachable(code: nil) == nil)
        #expect(!StudyLanguage.name(code: "fr").isEmpty)

        model.load(text: french, at: 12)
        await settle()
        #expect(model.languageCode == "fr")
        #expect(!model.isLanguageSupported)
        #expect(engine.spoken.isEmpty, "a French book is not read in an English voice")
        #expect(model.sentence == nil)
        #expect(model.explanation == nil)
        #expect(!model.isAtEnd)
        #expect(model.offset == 12)
    }

    @Test func aPageInAnotherLanguageDoesNotDecideTheBooksLanguage() {
        let english = String(repeating: "It was the best of times, it was the worst of times, it was the age of wisdom. ", count: 60)
        let quoted = "Longtemps, je me suis couché de bonne heure. Parfois, à peine ma bougie éteinte, mes yeux se fermaient. "
        let book = english + quoted + english
        #expect(StudyLanguage.code(of: book, near: english.utf16.count) == "en")
    }

    @Test func aBookWhoseLanguageCannotBeToldIsNotTaught() async {
        model.load(text: "12345 67890", at: 0)
        await settle()
        #expect(model.languageCode == nil)
        #expect(!model.isLanguageSupported)
        #expect(engine.spoken.isEmpty)
    }

    // MARK: Sharing the voice with reading aloud

    /// Reading aloud on the same speaker, as in the app, and a study mode that stops it.
    private func sharingTheVoice() -> (readAloud: ReadAloudModel, study: StudyModel) {
        let readAloud = ReadAloudModel(
            speaker: speaker, session: PlaybackSession(speaker: speaker, system: SilentPlaybackSystem()))
        let study = StudyModel(
            bookID: Self.bookID, speaker: speaker, store: store,
            stopOtherSpeech: { readAloud.stop() }, teacher: Self.teacherWithIntelligenceOff)
        return (readAloud, study)
    }

    @Test func stopsAnotherBookBeingReadAloudBeforeItSpeaks() async {
        let (readAloud, study) = sharingTheVoice()
        var savedPlace: Int?
        readAloud.start(
            bookID: "another", text: "Another book entirely. It goes on.\n\nAnd on.", at: 0, title: "Other", author: "",
            onStop: { savedPlace = $0 })
        await settle()
        #expect(readAloud.isReading("another"))
        #expect(engine.spoken.last?.text == "Another book entirely.")

        study.load(text: Self.text, at: 0)
        await settle()
        #expect(!readAloud.isActive, "the other window's reading has stopped")
        #expect(savedPlace == 0, "and saved its place")
        #expect(engine.spoken.last?.text == "It was the best of times.")
        #expect(speaker.current?.text == "It was the best of times.")
        #expect(speaker.pending.isEmpty, "nothing of the other book is left queued")
        #expect(study.isSpeaking)
        #expect(!study.hasHeard)

        engine.finish()
        await settle()
        #expect(study.hasHeard)
        #expect(!engine.isSpeaking, "the other book does not start up again")
    }

    @Test func givesWayWhenAnotherWindowStartsReadingAloud() async {
        let (readAloud, study) = sharingTheVoice()
        study.load(text: Self.text, at: 0)
        await settle()
        #expect(study.isSpeaking)

        readAloud.start(bookID: "another", text: "Another book entirely. It goes on.", at: 0, title: "Other", author: "")
        await settle()
        #expect(readAloud.isReading("another"))
        #expect(speaker.current?.text == "Another book entirely.", "the reading starts at once")
        #expect(!study.isSpeaking, "the sentence shows as stopped")
        #expect(study.hasHeard)
        #expect(study.spokenWord == nil)
        #expect(study.sentenceText == "It was the best of times.")

        // Words of the other book are not marked in the sentence.
        engine.reachWord(0..<7)
        await settle()
        #expect(study.spokenWord == nil)

        // Stopping or closing study mode leaves the other window's reading alone.
        study.stopSpeaking()
        study.close()
        await settle()
        #expect(readAloud.isReading("another"))
        #expect(engine.isSpeaking)

        // Asking for the sentence again takes the voice back.
        study.speak()
        await settle()
        #expect(!readAloud.isActive)
        #expect(speaker.current?.text == "It was the best of times.")
        #expect(study.isSpeaking)
    }

    @Test func noticesAnotherSpeakerEvenWhenItsOwnPiecesAreNotCancelled() async {
        // Something queued behind a long sentence, without stopping it first.
        let long = "Clause number one, " + (2..<60).map { "clause number \($0)," }.joined(separator: " ") + " and so it ends."
        model.load(text: long, at: 0)
        await settle()
        let own = 1 + speaker.pending.count
        #expect(own > 1)
        speaker.enqueue("Something else.", language: "en")
        for _ in 0..<own {
            #expect(model.isSpeaking)
            engine.finish()
            await settle()
        }
        #expect(speaker.current?.text == "Something else.")
        #expect(!model.isSpeaking)
        #expect(model.hasHeard)
    }

    @Test func aLateReportOfItsOwnSpeechIsNotTakenForAnotherSpeaker() async {
        model.load(text: Self.text, at: 0)
        // Moved on before the speaker's reports about the first sentence have arrived.
        model.next()
        await settle()
        #expect(model.sentenceText == "It was the worst of times.")
        #expect(model.isSpeaking)
        #expect(!model.hasHeard)
    }

    // MARK: Requests that answer late

    @Test func anAnswerToARequestTheReaderLeftChangesNothing() async throws {
        try store.save(sampleLesson, bookID: Self.bookID, sentence: "It was the worst of times.", language: .english)
        model.load(text: Self.text, at: 0)
        #expect(model.explanation == .loading)
        // Away before the first sentence's request has answered, to a sentence with a saved explanation.
        model.next()
        #expect(model.explanation == .ready(sampleLesson))
        await settle()
        #expect(model.explanation == .ready(sampleLesson), "the first sentence's answer is not shown here")

        // Away and back: one request is wanted, and the answer to the old one is dropped.
        model.previous()
        model.next()
        model.previous()
        #expect(model.explanation == .loading)
        await settle()
        #expect(model.explanation == .unavailable(.notEnabled))
        #expect(store.lesson(bookID: Self.bookID, sentence: "It was the best of times.", language: .english) == nil)
    }

    @Test func wordHeadingsAddOnlyWhatHelps() {
        func heading(_ surface: String, form: String, reading: String = "") -> String {
            LessonView.heading(for: WordNote(
                surface: surface, dictionaryForm: form, reading: reading, meaning: "", partOfSpeech: "", conjugation: ""))
        }
        #expect(heading("want", form: "want") == "want")
        #expect(heading("Want", form: "want") == "Want")
        #expect(heading("acknowledged", form: "acknowledge") == "acknowledged, from acknowledge")
        #expect(heading("食べた", form: "食べる", reading: "たべた") == "食べた (たべた), from 食べる")
    }

    @Test func aFailureIsPutInTermsOfTheSentence() {
        #expect(StudyModel.message(for: AIError.timedOut(seconds: 60)).contains("too long"))
        #expect(StudyModel.message(for: AIError.contextTooLong).contains("too long for Apple Intelligence"))
        #expect(StudyModel.message(for: AIError.failed("GenerationError error -1")) == "Apple Intelligence could not explain this sentence. Try again.")
        #expect(StudyModel.message(for: CocoaError(.fileNoSuchFile)) == "Apple Intelligence could not explain this sentence. Try again.")
        for error in [AIError.guardrail, .refusal, .busy] {
            #expect(!StudyModel.message(for: error).contains("rephras"), "the reader typed nothing to rephrase")
        }
    }

    @Test func everyReasonForNoExplanationsSaysWhatToDo() {
        for reason in [AIAvailability.Reason.deviceNotEligible, .notEnabled, .modelNotReady, .other] {
            #expect(!StudyMessage.title(for: reason).isEmpty)
            #expect(StudyMessage.detail(for: reason).contains("Apple Intelligence") || reason == .modelNotReady)
        }
        #expect(StudyMessage.detail(for: .notEnabled).contains("Settings"))
    }
}

/// Whether Apple's on-device model answers here. It does on a Mac with Apple Intelligence
/// turned on, whose model the iOS Simulator uses; it does not on CI. Reporting itself
/// available is not enough: a simulator older than the Mac's model says it is available and
/// then fails every request, so the model is asked for one word.
private let modelAnswers = Task { @MainActor in
    guard AIAvailability.onDevice.isAvailable else { return false }
    do {
        _ = try await LanguageModelSession().respond(to: "Reply with the one word: ready")
        return true
    } catch {
        return false
    }
}

/// Waits for the explanation being written to arrive or fail.
@MainActor
private func explanationSettled(_ model: StudyModel) async -> StudyModel.Explanation? {
    while model.explanation == .loading {
        await withCheckedContinuation { continuation in
            withObservationTracking {
                _ = model.explanation
            } onChange: {
                continuation.resume()
            }
        }
        await Task.yield()
    }
    return model.explanation
}

/// These tests ask Apple's on-device model for real explanations, through LanguageKit.
@MainActor
@Suite(.serialized, .enabled("Needs Apple Intelligence: run on a Mac with it turned on, in a simulator that can use the Mac's model") { await modelAnswers.value })
struct StudyModelLiveTests {
    static let opening = """
    It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife.

    However little known the feelings or views of such a man may be on his first entering a neighbourhood, this truth is so well fixed in the minds of the surrounding families, that he is considered as the rightful property of some one or other of their daughters.

    “My dear Mr. Bennet,” said his lady to him one day, “have you heard that Netherfield Park is let at last?”
    """
    static let bookID = "OL66554W"

    let engine = SilentEngine()
    let speaker: Speaker
    let folder = temporaryFolder()

    init() {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        speaker = Speaker(
            preferences: VoicePreferences(defaults: defaults),
            catalog: VoiceCatalog(systemVoices: ReadAloudTests.NoVoices(), neuralVoices: []),
            systemEngine: engine, neuralEngine: engine, audioSession: UnmanagedAudioSession())
    }

    /// The teacher the app uses, with room for a slow first answer.
    static func liveTeacher(_ language: TextLanguage) -> SentenceTeacher {
        SentenceTeacher(language: language, client: AIClient(cache: nil, timeout: 120))
    }

    private func describe(_ lesson: SentenceLesson) -> String {
        var lines = ["plain: \(lesson.translation)"]
        lines += lesson.words.map { "word: \(LessonView.heading(for: $0)) [\($0.partOfSpeech)] = \($0.meaning) | \($0.conjugation)" }
        lines += lesson.characters.map { "character: \($0.character) \($0.meanings) on \($0.onReadings) kun \($0.kunReadings) words \($0.commonWords)" }
        lines += lesson.grammar.map { "grammar: \($0.pattern) = \($0.explanation)" }
        return lines.joined(separator: "\n")
    }

    /// A Japanese sentence as study mode shows it: the dictionary's words and kanji, with
    /// what the model wrote of the same words.
    private func describe(_ gloss: SentenceGloss, with lesson: SentenceLesson) -> String {
        let merged = LessonView.rows(for: gloss, lesson: lesson)
        var lines = ["translation: \(lesson.translation)"]
        lines += merged.rows.map { "word: \($0.heading) [\($0.partOfSpeech)] = \($0.meanings.joined(separator: "; ")) | here: \($0.inContext) | \($0.conjugation)" }
        lines += merged.others.map { "model's word: \(LessonView.heading(for: $0)) = \($0.meaning)" }
        lines += gloss.kanji.map { kanji in
            "kanji: \(kanji.literal) \(kanji.meanings.joined(separator: ", ")) | on \(kanji.onReadings.joined(separator: "、")) | kun \(kanji.kunReadings.joined(separator: "、")) | \(LessonView.facts(about: kanji) ?? "") | \(kanji.commonWords.map(LessonView.line(for:)).joined(separator: " / "))"
        }
        lines += lesson.grammar.map { "grammar: \($0.pattern) = \($0.explanation)" }
        return lines.joined(separator: "\n")
    }

    static let japaneseOpening = "　吾輩は猫である。名前はまだ無い。\n\n　どこで生れたかとんと見当がつかぬ。何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。"

    @Test func explainsAJapaneseSentenceWithTheDictionaryAndSavesIt() async throws {
        let bookID = "aozora-000789"
        let model = StudyModel(bookID: bookID, speaker: speaker, store: LessonStore(directory: folder), teacher: StudyLanguage.teacher(for:dictionary:))
        model.load(text: Self.japaneseOpening, at: 0, language: "ja")
        #expect(model.language == .japanese)
        #expect(model.sentenceText == "吾輩は猫である。")
        #expect(model.explanation == .loading)
        // The dictionary's notes are there before the model answers.
        let gloss = try #require(model.gloss)
        #expect(gloss.words.map(\.surface) == ["吾輩", "は", "猫", "で", "ある"])
        #expect(gloss.kanji.map(\.literal) == ["吾", "輩", "猫"])

        let explanation = await explanationSettled(model)
        guard case .ready(let lesson) = explanation else {
            Issue.record("No explanation: \(String(describing: explanation))")
            return
        }
        print("STUDY-LESSON japanese\n\(model.sentenceText)\n\(describe(gloss, with: lesson))\nSTUDY-LESSON model's own\n\(describe(lesson))\nSTUDY-LESSON end")
        #expect(!lesson.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(engine.spoken.first?.language == "ja")
        model.close()

        // The next launch, with no model to ask: the lesson was saved for this book and
        // sentence, as Japanese, and the dictionary's notes come with it.
        let later = StudyModel(
            bookID: bookID, speaker: speaker, store: LessonStore(directory: folder),
            teacher: StudyModelTests.teacherWithIntelligenceOff)
        later.load(text: Self.japaneseOpening, at: 0, language: "ja")
        #expect(later.explanation == .ready(lesson))
        #expect(later.gloss == gloss)
        #expect(LessonStore(directory: folder).lesson(bookID: bookID, sentence: "吾輩は猫である。", language: .japanese)?.lesson == lesson)

        // A longer sentence, with conjugated verbs and more kanji.
        later.close()
        let second = StudyModel(bookID: bookID, speaker: speaker, store: LessonStore(directory: folder), teacher: StudyLanguage.teacher(for:dictionary:))
        second.load(text: Self.japaneseOpening, at: (Self.japaneseOpening as NSString).range(of: "何でも").location, language: "ja")
        let longer = await explanationSettled(second)
        if case .ready(let lesson) = longer, let gloss = second.gloss {
            print("STUDY-LESSON japanese longer\n\(second.sentenceText)\n\(describe(gloss, with: lesson))\nSTUDY-LESSON end")
        } else {
            // Whatever the model does with a long sentence, the reader is told, and the
            // dictionary's notes are still there.
            print("STUDY-LESSON japanese longer: \(String(describing: longer))")
            #expect(second.gloss != nil)
        }
        second.close()
    }

    @Test func explainsASentenceOnceAndSavesIt() async throws {
        let model = StudyModel(
            bookID: Self.bookID, speaker: speaker, store: LessonStore(directory: folder), teacher: Self.liveTeacher)
        model.load(text: Self.opening, at: 0)
        #expect(model.explanation == .loading)
        let explanation = await explanationSettled(model)
        guard case .ready(let lesson) = explanation else {
            Issue.record("No explanation: \(String(describing: explanation))")
            return
        }
        print("STUDY-LESSON first\n\(model.sentenceText)\n\(describe(lesson))\nSTUDY-LESSON end")
        #expect(!lesson.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        #expect(lesson.characters.isEmpty, "English has no characters to teach")
        model.close()

        // The next launch: a new store on the same folder, and no model to ask. The same
        // explanation is there, so it was saved and is not written again.
        let later = StudyModel(
            bookID: Self.bookID, speaker: speaker, store: LessonStore(directory: folder),
            teacher: StudyModelTests.teacherWithIntelligenceOff)
        later.load(text: Self.opening, at: 0)
        #expect(later.explanation == .ready(lesson))
        later.close()
    }

    @Test func writesAnotherExplanationWhenTheReaderTurnsOneDown() async throws {
        let store = LessonStore(directory: folder)
        let recorder = AIExchangeRecorder()
        let model = StudyModel(bookID: Self.bookID, speaker: speaker, store: store) { language in
            SentenceTeacher(language: language, client: AIClient(cache: nil, timeout: 120, log: recorder.log))
        }
        let second = (Self.opening as NSString).range(of: "However").location
        model.load(text: Self.opening, at: second)
        guard case .ready(let first) = await explanationSettled(model) else {
            Issue.record("No explanation: \(String(describing: model.explanation))")
            return
        }
        print("STUDY-LESSON second\n\(model.sentenceText)\n\(describe(first))\nSTUDY-LESSON end")
        #expect(recorder.takeExchanges().allSatisfy { $0.feedback == nil }, "a first explanation has no note")

        let note = "Say what 'rightful property' means here."
        model.regenerate(note: note)
        #expect(model.explanation == .loading)
        // Away and back while it is being written: the request left behind is cancelled, and
        // if it answers anyway its answer must not be saved over the one wanted.
        model.next()
        model.previous()
        #expect(model.explanation == .ready(first), "the saved explanation shows until another is asked for")
        model.regenerate(note: note)
        guard case .ready(let rewritten) = await explanationSettled(model) else {
            Issue.record("No second explanation: \(String(describing: model.explanation))")
            return
        }
        print("STUDY-LESSON rewritten after note: \(note)\n\(describe(rewritten))\nSTUDY-LESSON end")
        #expect(!rewritten.translation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let saved = try #require(store.lesson(bookID: Self.bookID, sentence: model.sentenceText, language: .english))
        #expect(saved.lesson == rewritten)
        #expect(saved.rejected.map(\.lesson) == [first])
        #expect(saved.rejected.map(\.note) == [note])
        // The note went to the teacher as the reader's feedback: it is in the prompt and the
        // log, and the surrounding text is left as the book has it.
        let rewrites = recorder.takeExchanges()
        #expect(rewrites.last?.feedback == note)
        #expect(rewrites.last?.prompt.contains(note) == true)

        // The same for a sentence's first explanation: asked for, left, and come back to.
        model.next()
        model.previous()
        model.next()
        guard case .ready(let third) = await explanationSettled(model) else {
            Issue.record("No explanation after coming back: \(String(describing: model.explanation))")
            return
        }
        await settle()
        let savedThird = try #require(store.lesson(bookID: Self.bookID, sentence: model.sentenceText, language: .english))
        #expect(savedThird.lesson == third, "what is saved is what is shown")
        #expect(savedThird.rejected.isEmpty)
        model.close()
    }
}
