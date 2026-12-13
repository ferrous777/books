import AIKit
import AIKitLanguage
import Foundation
import Observation
import os
import SpeechKit

/// Which languages study mode teaches, and who teaches each.
enum StudyLanguage {
    /// English for now. Japanese joins once its dictionary and its lesson layout are in.
    static let supported: Set<TextLanguage> = [.english]

    /// The language of the text around a place in a book. English when it cannot be told.
    static func language(of text: String, near offset: Int) -> TextLanguage {
        let string = text as NSString
        let sampleLength = 2000
        let start = max(0, min(offset, string.length - sampleLength))
        let sample = string.substring(with: NSRange(location: start, length: min(sampleLength, string.length - start)))
        return TextLanguage.detect(in: sample) ?? .english
    }

    /// The teacher for a language. Japanese will pass its dictionary here.
    ///
    /// AIKit's own cache is off: `LessonStore` is what keeps explanations, and with the cache
    /// on, asking for a new explanation of a sentence would return the old one.
    @MainActor
    static func teacher(for language: TextLanguage) -> SentenceTeacher {
        SentenceTeacher(language: language, client: AIClient(cache: nil, timeout: 60))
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
    private(set) var language = TextLanguage.english
    private(set) var canGoBack = false

    /// True when the reader has moved past the last sentence.
    var isAtEnd: Bool { isLoaded && isLanguageSupported && sentence == nil }

    var isLanguageSupported: Bool { StudyLanguage.supported.contains(language) }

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
    @ObservationIgnored private let makeTeacher: @MainActor (TextLanguage) -> SentenceTeacher
    @ObservationIgnored private var teacher: SentenceTeacher?
    @ObservationIgnored private var study: StudyText?
    @ObservationIgnored private var startOffset = 0
    /// Where each piece being spoken starts in the sentence, by its request.
    @ObservationIgnored private var speaking: [UUID: Int] = [:]
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var lessonTask: Task<Void, Never>?
    /// What the reader said was wrong with the explanation being replaced; `nil` when the
    /// one being written is the sentence's first.
    @ObservationIgnored private var rejection: String?

    private static let log = Logger(subsystem: "Books", category: "Study")

    /// - Parameter teacher: Makes the teacher for the book's language.
    init(
        bookID: String, speaker: Speaker, store: LessonStore,
        teacher: @escaping @MainActor (TextLanguage) -> SentenceTeacher = StudyLanguage.teacher(for:)
    ) {
        self.bookID = bookID
        self.speaker = speaker
        self.store = store
        makeTeacher = teacher
    }

    /// Opens a book at the sentence that holds a text offset, and reads it aloud.
    func load(text: String, at offset: Int) {
        startOffset = offset
        let study = StudyText(text)
        self.study = study
        language = StudyLanguage.language(of: text, near: offset)
        isLoaded = true
        guard isLanguageSupported else { return }
        teacher = makeTeacher(language)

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
        rejection = nil
        self.sentence = sentence
        sentenceText = sentence.map { study.string(in: $0) } ?? ""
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
        // A voice can only take so much at once, so a long sentence goes in pieces, as it
        // does when reading aloud.
        let pieces = ReadAloudModel.pieces(
            of: sentence, in: study.text as NSString, limit: ReadAloudModel.defaultPieceLimit)
        for (index, piece) in pieces.enumerated() {
            let text = study.string(in: piece)
            let id = index == 0
                ? speaker.speak(text, language: language.rawValue)
                : speaker.enqueue(text, language: language.rawValue)
            if let id {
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
        case .started, .paused, .resumed, .queueFinished:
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
    ///   wrong with it. A new one is then written whatever is saved.
    private func explain(replacing rejection: String? = nil) {
        lessonTask?.cancel()
        lessonTask = nil
        guard let study, let teacher, let sentence else { return }
        let text = sentenceText
        if rejection == nil, let saved = store.lesson(bookID: bookID, sentence: text, language: language) {
            explanation = .ready(saved.lesson)
            return
        }
        self.rejection = rejection
        explanation = .loading
        let context = Self.context(surrounding: study.context(for: sentence), rejection: rejection)
        lessonTask = Task { [weak self, store, bookID, language] in
            do {
                let lesson = try await teacher.lesson(for: text, context: context)
                // Saved even if the reader has moved on, so the work is not done twice.
                do {
                    try store.save(lesson, bookID: bookID, sentence: text, language: language, rejectionNote: rejection)
                } catch {
                    // The explanation is still shown; it will be written again next time.
                    Self.log.error("Could not save an explanation: \(error.localizedDescription)")
                }
                guard let self, !Task.isCancelled, self.sentence == sentence else { return }
                self.rejection = nil
                self.explanation = .ready(lesson)
            } catch is CancellationError {
                // The reader moved on; whoever cancelled this has set what shows next.
            } catch {
                guard let self, !Task.isCancelled, self.sentence == sentence else { return }
                if case .unavailable(let reason) = error as? AIError {
                    self.explanation = .unavailable(reason)
                } else {
                    Self.log.error("Could not write an explanation: \(String(describing: error))")
                    self.explanation = .failed(Self.message(for: error))
                }
            }
        }
    }

    /// What to tell the reader when the model could not explain a sentence. AIKit's own
    /// messages speak of what the person typed, and here they typed nothing.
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

    /// What the teacher is given besides the sentence: the text around it and, when the
    /// reader turned an explanation down, that they did and why. AIKit's teacher has no
    /// separate place for the reader's note, so it travels with the surrounding text.
    static func context(surrounding: String?, rejection: String?) -> String? {
        guard let rejection else { return surrounding }
        let request = rejection.isEmpty
            ? "The reader was not satisfied with an earlier explanation of the sentence. Write a better one."
            : "The reader was not satisfied with an earlier explanation of the sentence and said: \"\(rejection)\". Put that right in this one."
        return [surrounding, request].compactMap { $0 }.joined(separator: "\n")
    }
}
