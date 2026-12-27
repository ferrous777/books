import AIKit
import LanguageKit
import LanguageKitDictionary
import Foundation
import NaturalLanguage
import Observation
import os
import SpeechKit

/// Which languages study mode teaches, and who teaches each.
enum StudyLanguage {
    /// English, for a reader at home in it, and Japanese, for a learner.
    static let supported: Set<TextLanguage> = [.english, .japanese]

    /// The language a book is written in, as a BCP 47 code such as "en" or "fr". `nil` when
    /// it cannot be told. Any language is recognised, not only those study mode teaches, so
    /// a French book is known to be French and is not taken for English.
    ///
    /// Samples are taken at the reader's place and through the book, so a page quoted in
    /// another language does not decide it.
    static func code(of text: String, near offset: Int) -> String? {
        let string = text as NSString
        let length = string.length
        let sampleLength = 1000
        let recognizer = NLLanguageRecognizer()
        var sampled: [Range<Int>] = []
        for place in [offset, length / 4, length / 2, length * 3 / 4] {
            let start = max(0, min(place, length - sampleLength))
            let range = start..<min(start + sampleLength, length)
            guard !range.isEmpty, !sampled.contains(where: { $0.overlaps(range) }) else { continue }
            sampled.append(range)
            recognizer.processString(string.substring(with: NSRange(location: range.lowerBound, length: range.count)))
        }
        return recognizer.dominantLanguage.map(\.rawValue)
    }

    /// The language to teach a book in, or `nil` when study mode does not teach its language
    /// or the language could not be told.
    static func teachable(code: String?) -> TextLanguage? {
        guard let code, let language = TextLanguage(code: code), supported.contains(language) else { return nil }
        return language
    }

    /// A language's name for the reader, such as "French".
    static func name(code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }

    /// The one client every teacher asks through. AIKit's own cache is off: `LessonStore` is
    /// what keeps explanations. In debug builds each request is logged to the console, with
    /// the reader's note when an explanation is being replaced. AIKit's console log (3.1.0
    /// or later) prints nothing in a release build: requests carry the book's text and
    /// whatever the reader wrote, which do not belong in a release build's log.
    @MainActor
    static let client = AIClient(cache: nil, timeout: lessonTimeout(for: .english), log: .console(label: "Books"))

    /// How many seconds a lesson in a language may take to write. A Japanese lesson covers
    /// every word and kanji, so it takes longer.
    static func lessonTimeout(for language: TextLanguage) -> Double {
        switch language {
        case .english: 60
        case .japanese: 120
        }
    }

    /// The teacher for a language. The Japanese teacher is given dictionary meanings,
    /// which it is told to prefer over its own; without them it still teaches, from what
    /// the model knows.
    @MainActor
    static func teacher(for language: TextLanguage, dictionary: (any DictionaryLookup)?) -> SentenceTeacher {
        switch language {
        case .english: SentenceTeacher(language: language, client: client)
        case .japanese: SentenceTeacher(language: language, client: client, dictionary: dictionary)
        }
    }
}

/// Study mode for one book: reads a sentence aloud, then explains its hard words and
/// constructions, and waits for the reader before moving to the next sentence.
@MainActor
@Observable
final class StudyModel {
    /// Where the explanation of the sentence on screen has got to.
    enum Explanation: Equatable {
        case loading
        case ready(SentenceLesson)
        /// Apple Intelligence cannot answer on this device now.
        case unavailable(AIAvailability.Reason)
        /// The model could not write one. The message says why.
        case failed(String)
    }

    /// The sentence being studied, as a UTF-16 range in the book. `nil` before the book
    /// has loaded and after the last sentence.
    private(set) var sentence: Range<Int>?
    private(set) var sentenceText = ""
    /// `nil` when there is no sentence to explain.
    private(set) var explanation: Explanation?
    private(set) var isSpeaking = false
    /// True once the sentence has been read aloud, or the reader stopped the reading. The
    /// explanation is held back until then, so the reader hears the sentence first.
    private(set) var hasHeard = false
    /// The word being spoken, as a UTF-16 range in `sentenceText`. `nil` between words and
    /// for voices that report none.
    private(set) var spokenWord: Range<Int>?
    private(set) var isLoaded = false
    /// The language the book is taught in. Only means anything when `isLanguageSupported`.
    private(set) var language = TextLanguage.english
    /// The language the book was found to be in, as a BCP 47 code. `nil` when it could not
    /// be told.
    private(set) var languageCode: String?
    /// False for a book in a language study mode does not teach.
    private(set) var isLanguageSupported = false
    private(set) var canGoBack = false
    /// For a Japanese sentence, what the dictionary says of its words and kanji. It needs
    /// no model, so it is there as soon as the sentence is. `nil` in other languages, and
    /// when the dictionary cannot be read.
    private(set) var gloss: SentenceGloss?
    /// Why there are no dictionary notes for a Japanese book, when the app's dictionary
    /// is missing or cannot be read.
    private(set) var dictionaryProblem: JapaneseDictionary.Failure?

    /// True when the reader has moved past the last sentence.
    var isAtEnd: Bool { isLoaded && isLanguageSupported && sentence == nil }

    /// The reader's place, to hand back to the reader when study mode closes: the start of
    /// the sentence being studied, or the end of the book after the last one. Where study mode
    /// has nothing to teach, the place it was opened at.
    var offset: Int {
        guard isLoaded, isLanguageSupported, let study else { return startOffset }
        return sentence?.lowerBound ?? study.text.utf16.count
    }

    @ObservationIgnored private let bookID: String
    @ObservationIgnored private let speaker: Speaker
    @ObservationIgnored private let store: LessonStore
    /// Stops whatever else is using the voice, before study mode speaks.
    @ObservationIgnored private let stopOtherSpeech: @MainActor () -> Void
    /// The state of the neural voices' model, so a sentence is not kept waiting on its download.
    @ObservationIgnored private let voiceModelState: @MainActor () -> KokoroModel.State
    /// False in the Simulator, where a system voice reads in place of a neural one.
    @ObservationIgnored private let neuralVoicesCanRun: Bool
    @ObservationIgnored private let makeTeacher: @MainActor (TextLanguage, (any DictionaryLookup)?) -> SentenceTeacher
    /// The dictionary's words for the sentence being taught, which the Japanese teacher
    /// is given to go by.
    @ObservationIgnored private var hints: SentenceHints?
    @ObservationIgnored private let dictionary: Result<JapaneseDictionary, JapaneseDictionary.Failure>
    @ObservationIgnored private var teacher: SentenceTeacher?
    @ObservationIgnored private var study: StudyText?
    @ObservationIgnored private var startOffset = 0
    /// Where each piece being spoken starts in the sentence, by its request.
    @ObservationIgnored private var speaking: [UUID: Int] = [:]
    /// Every request study mode has made of the speaker, so that a late report about one of
    /// its own is not taken for someone else speaking.
    @ObservationIgnored private var requested: Set<UUID> = []
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var lessonTask: Task<Void, Never>?
    /// The one request for an explanation whose answer is wanted. A request the reader has
    /// moved away from, or replaced, may still answer after it is cancelled; its answer is
    /// neither saved nor shown, so it can never take the place of a newer one.
    @ObservationIgnored private var wantedRequest: UUID?
    /// What the reader said was wrong with the explanation being replaced; `nil` when the
    /// one being written is the sentence's first.
    @ObservationIgnored private var rejection: String?

    private static let log = Logger(subsystem: "Books", category: "Study")

    /// - Parameters:
    ///   - stopOtherSpeech: Stops anything else speaking through the same speaker, such as
    ///     a book being read aloud in another window. Called before study mode speaks.
    ///   - teacher: Makes the teacher for the book's language, given the dictionary
    ///     meanings to teach from when the language has a dictionary.
    ///   - dictionary: The Japanese dictionary, or why it cannot be used.
    init(
        bookID: String, speaker: Speaker, store: LessonStore,
        stopOtherSpeech: @escaping @MainActor () -> Void = {},
        teacher: @escaping @MainActor (TextLanguage, (any DictionaryLookup)?) -> SentenceTeacher = StudyLanguage.teacher(for:dictionary:),
        dictionary: Result<JapaneseDictionary, JapaneseDictionary.Failure> = JapaneseDictionary.shared,
        voiceModelState: @escaping @MainActor () -> KokoroModel.State = { KokoroModel.shared.state },
        neuralVoicesCanRun: Bool = VoiceModelStatus.neuralVoicesCanRun
    ) {
        self.dictionary = dictionary
        self.voiceModelState = voiceModelState
        self.neuralVoicesCanRun = neuralVoicesCanRun
        self.bookID = bookID
        self.speaker = speaker
        self.store = store
        self.stopOtherSpeech = stopOtherSpeech
        makeTeacher = teacher
    }

    /// With a teacher that takes no dictionary.
    convenience init(
        bookID: String, speaker: Speaker, store: LessonStore,
        stopOtherSpeech: @escaping @MainActor () -> Void = {},
        teacher: @escaping @MainActor (TextLanguage) -> SentenceTeacher,
        dictionary: Result<JapaneseDictionary, JapaneseDictionary.Failure> = JapaneseDictionary.shared
    ) {
        self.init(
            bookID: bookID, speaker: speaker, store: store, stopOtherSpeech: stopOtherSpeech,
            teacher: { language, _ in teacher(language) }, dictionary: dictionary)
    }

    /// Opens a book at the sentence that holds a text offset, and reads it aloud.
    /// - Parameter language: The book's language as a BCP 47 code, where its source says.
    ///   Otherwise it is worked out from the text.
    func load(text: String, at offset: Int, language declared: String? = nil) {
        startOffset = offset
        languageCode = declared ?? StudyLanguage.code(of: text, near: offset)
        let study = StudyText(text, language: languageCode)
        self.study = study
        isLoaded = true
        guard let language = StudyLanguage.teachable(code: languageCode) else { return }
        self.language = language
        isLanguageSupported = true
        if language == .japanese {
            switch dictionary {
            case .success(let dictionary):
                hints = SentenceHints(dictionary: dictionary)
            case .failure(let problem):
                dictionaryProblem = problem
                Self.log.error("The Japanese dictionary cannot be used: \(String(describing: problem))")
            }
        }
        teacher = makeTeacher(language, hints)

        let events = speaker.events()
        listener = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
        show(study.sentence(at: offset))
    }

    // MARK: - Moving

    /// Moves on to the next sentence, or past the last one to the end of the book.
    func next() {
        guard let study, let sentence else { return }
        show(study.sentence(after: sentence))
    }

    /// Goes back a sentence. From the end of the book, back to the last sentence.
    func previous() {
        guard let study else { return }
        let length = study.text.utf16.count
        guard let previous = study.sentence(before: sentence ?? length..<length) else { return }
        show(previous)
    }

    private func show(_ sentence: Range<Int>?) {
        guard let study else { return }
        quiet()
        lessonTask?.cancel()
        lessonTask = nil
        wantedRequest = nil
        rejection = nil
        self.sentence = sentence
        sentenceText = sentence.map { study.string(in: $0) } ?? ""
        gloss = nil
        if language == .japanese, sentence != nil, case .success(let dictionary) = dictionary {
            gloss = SentenceGloss.make(for: sentenceText, dictionary: dictionary)
        }
        hasHeard = false
        let length = study.text.utf16.count
        canGoBack = study.sentence(before: sentence ?? length..<length) != nil
        guard sentence != nil else {
            explanation = nil
            return
        }
        explain()
        speak()
    }

    // MARK: - Speech

    /// Reads the sentence aloud from its start.
    func speak() {
        guard let study, let sentence else { return }
        quiet()
        // The speaker is shared with reading aloud, and has one user at a time.
        stopOtherSpeech()
        // A voice can only take so much at once, so a long sentence goes in pieces, as it
        // does when reading aloud.
        let pieces = ReadAloudModel.pieces(
            of: sentence, in: study.text as NSString, limit: ReadAloudModel.pieceLimit(for: language.rawValue))
        // Study mode has nowhere to show a download, so while a neural voice's model is not
        // on the device a system voice reads instead of waiting for it, or failing without it.
        let voice = VoiceModelStatus.standIn(
            for: language.rawValue, speaker: speaker, model: voiceModelState, neuralVoicesCanRun: neuralVoicesCanRun)
        for (index, piece) in pieces.enumerated() {
            let text = study.string(in: piece)
            let id = index == 0
                ? speaker.speak(text, language: language.rawValue, voice: voice)
                : speaker.enqueue(text, language: language.rawValue, voice: voice)
            if let id {
                requested.insert(id)
                speaking[id] = piece.lowerBound - sentence.lowerBound
            }
        }
        isSpeaking = !speaking.isEmpty
        // Nothing a voice can say, such as a row of asterisks: there is nothing to wait for.
        if !isSpeaking { hasHeard = true }
    }

    /// Stops the voice. The explanation shows, as it does when the sentence ends.
    func stopSpeaking() {
        guard isSpeaking else { return }
        quiet()
        hasHeard = true
    }

    func toggleSpeech() {
        isSpeaking ? stopSpeaking() : speak()
    }

    /// Stops everything, for when study mode closes.
    func close() {
        stopSpeaking()
        listener?.cancel()
        listener = nil
        lessonTask?.cancel()
        lessonTask = nil
        wantedRequest = nil
    }

    /// Silences the voice without counting the sentence as heard.
    private func quiet() {
        guard !speaking.isEmpty else { return }
        // Forgotten first, so the cancellations the speaker reports are not taken for the
        // voice giving up.
        speaking = [:]
        spokenWord = nil
        isSpeaking = false
        speaker.stop()
    }

    private func handle(_ event: SpeechEvent) {
        switch event {
        case .willSpeak(let id, let range):
            guard let start = speaking[id] else { return }
            spokenWord = (start + range.lowerBound)..<(start + range.upperBound)
        case .finished(let id), .cancelled(let id):
            // A piece the voice could not speak is passed over; the sentence is on screen.
            guard speaking.removeValue(forKey: id) != nil else { return }
            spokenWord = nil
            if speaking.isEmpty {
                isSpeaking = false
                hasHeard = true
            }
        case .started(let request):
            // Something else has started speaking through the shared speaker, such as a book
            // read aloud in another window. The voice is no longer study mode's: the sentence
            // shows as stopped, and what is speaking is left alone.
            guard !speaking.isEmpty, !requested.contains(request.id) else { return }
            speaking = [:]
            spokenWord = nil
            isSpeaking = false
            hasHeard = true
        case .paused, .resumed, .queueFinished:
            break
        }
    }

    // MARK: - Explanations

    /// Asks again after a failure, or once Apple Intelligence may have become available.
    func retry() {
        switch explanation {
        case .failed, .unavailable: explain(replacing: rejection)
        case .loading, .ready, nil: break
        }
    }

    /// Asks again if Apple Intelligence was unavailable, for when the reader comes back
    /// from turning it on in Settings.
    func retryIfUnavailable() {
        if case .unavailable = explanation { retry() }
    }

    /// Writes a new explanation in place of the one showing, which the reader turned down.
    /// - Parameter note: What the reader said was wrong with it. May be empty.
    func regenerate(note: String = "") {
        guard case .ready = explanation else { return }
        explain(replacing: note.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Shows the sentence's saved explanation, or has one written and saves it.
    /// - Parameter rejection: When the reader turned the saved one down, what they said was
    ///   wrong with it. A new one is then written whatever is saved, and the teacher puts
    ///   the note into its prompt.
    private func explain(replacing rejection: String? = nil) {
        lessonTask?.cancel()
        lessonTask = nil
        wantedRequest = nil
        guard let study, let teacher, let sentence else { return }
        let text = sentenceText
        if rejection == nil, let saved = store.lesson(bookID: bookID, sentence: text, language: language) {
            explanation = .ready(saved.lesson)
            return
        }
        self.rejection = rejection
        explanation = .loading
        hints?.use(gloss)
        // LanguageKit cuts these to what a lesson's request can carry.
        let (before, after) = study.surroundings(of: sentence)
        let timeout = StudyLanguage.lessonTimeout(for: teacher.language)
        let request = UUID()
        wantedRequest = request
        lessonTask = Task { [weak self, store, bookID, language] in
            do {
                let lesson = try await teacher.lesson(for: text, before: before, after: after, feedback: rejection, timeout: timeout)
                // Checked before saving as well as before showing: only the request still
                // wanted may write, so an old answer that arrives late replaces nothing.
                guard let self, self.wantedRequest == request else { return }
                self.wantedRequest = nil
                do {
                    try store.save(lesson, bookID: bookID, sentence: text, language: language, rejectionNote: rejection)
                } catch {
                    // The explanation is still shown; it will be written again next time.
                    Self.log.error("Could not save an explanation: \(error.localizedDescription)")
                }
                self.rejection = nil
                self.explanation = .ready(lesson)
            } catch is CancellationError {
                // The reader moved on; whoever cancelled this has set what shows next.
            } catch {
                guard let self, self.wantedRequest == request else { return }
                self.wantedRequest = nil
                if case .unavailable(let reason) = error as? AIError {
                    self.explanation = .unavailable(reason)
                } else {
                    Self.log.error("Could not write an explanation: \(String(describing: error))")
                    self.explanation = .failed(Self.message(for: error))
                }
            }
        }
    }

    /// What to tell the reader when the model could not explain a sentence. The reader typed
    /// nothing, so nothing here asks them to rephrase. AIKit has messages for that case too
    /// (`AIError.message(for: .supplied)`), but they cannot say "this sentence" or that the
    /// reader can move on, and for an unknown failure they show the system's own wording.
    static func message(for error: any Error) -> String {
        switch error as? AIError {
        case .guardrail: "Apple Intelligence's safety filter stopped the explanation of this sentence. You can try again, or move on."
        case .refusal: "Apple Intelligence declined to explain this sentence. You can try again, or move on."
        case .timedOut: "Apple Intelligence took too long over this sentence. Try again."
        case .contextTooLong: "This sentence is too long for Apple Intelligence on this device."
        case .busy: "Apple Intelligence is busy. Try again in a moment."
        default: "Apple Intelligence could not explain this sentence. Try again."
        }
    }

}
