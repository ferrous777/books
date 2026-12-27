import Foundation
import Observation
import SpeechKit
import SpeechKitPlayback
import UIKit

/// Reads a book aloud from the reader's place, a sentence at a time, and reports the
/// sentence and word being spoken so the page can highlight them and turn itself.
@MainActor
@Observable
final class ReadAloudModel {
    /// True from `start` until `stop` or the end of the book, whether playing or paused.
    private(set) var isActive = false
    /// A new value for each reading started, so whoever started one can tell it from a later one.
    private(set) var readingID: UUID?
    /// True when the last reading ended because the reader screen reading it closed, as when
    /// the reader goes from one book to another: the screen now showing carries on with its book.
    private(set) var endedByLeaving = false
    /// The word being spoken, as a UTF-16 range in the book. `nil` between words. System and
    /// neural voices both report their words; a Japanese neural voice's are estimated.
    private(set) var wordRange: Range<Int>?
    /// The sentence being spoken, as a UTF-16 range in the book. Known for every voice,
    /// because each sentence is handed to the speaker on its own.
    private(set) var sentenceRange: Range<Int>?
    /// The book being read, so a second window showing another book ignores this reading.
    private(set) var bookID: String?
    /// Where reading aloud has got to in the book.
    private(set) var offset = 0
    /// Why the last reading stopped by itself, when a neural voice's model could not be
    /// downloaded, and the book it was reading. Cleared when a reading starts.
    private(set) var voiceProblem: VoiceProblem?

    struct VoiceProblem: Equatable {
        let bookID: String
        let message: String
    }

    /// Why the last reading of this book stopped by itself, if it did.
    func voiceProblem(in id: String) -> String? {
        voiceProblem?.bookID == id ? voiceProblem?.message : nil
    }

    /// Forgets the problem, once the reader has been told of it.
    func clearVoiceProblem() {
        voiceProblem = nil
    }

    var isPlaying: Bool { isActive && speaker.isSpeaking }

    /// True while this book is the one being read, playing or paused.
    func isReading(_ id: String) -> Bool {
        isActive && bookID == id
    }

    /// The word being spoken, if it is in this book.
    func wordRange(in id: String) -> Range<Int>? {
        bookID == id ? wordRange : nil
    }

    /// The sentence being spoken, if it is in this book.
    func sentenceRange(in id: String) -> Range<Int>? {
        bookID == id ? sentenceRange : nil
    }

    let speaker: Speaker
    /// Called as reading moves on, so the reader can follow. The flag is true when the
    /// place was moved on purpose (a tap, or the lock screen's skip and back buttons), when
    /// the page may need to go back as well as forward.
    @ObservationIgnored private var onMove: (@MainActor (Int, Bool) -> Void)?
    /// Called once when reading stops, with the place to save.
    @ObservationIgnored private var onStop: (@MainActor (Int) -> Void)?

    @ObservationIgnored let session: PlaybackSession
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var language = "en"
    @ObservationIgnored private var isJapanese = false
    @ObservationIgnored private var paragraphs: [Range<Int>] = []
    /// Index of the next paragraph to split into sentences.
    @ObservationIgnored private var nextParagraph = 0
    /// Sentences of the paragraphs already opened that are still to be handed to the speaker.
    @ObservationIgnored private var waitingSentences: [Range<Int>] = []
    /// The piece each queued request speaks, as a range in the book, where in the book
    /// speaking it starts (later than the piece when reading began part-way through it),
    /// and the voice it was queued with, which a change of voice afterwards does not alter.
    @ObservationIgnored private var queued: [UUID: (range: Range<Int>, from: Int, voiceID: String?)] = [:]
    @ObservationIgnored private var listener: Task<Void, Never>?
    /// The longest piece handed to the voice at once. Shrinks for the rest of a reading
    /// when the voice cannot speak a piece, as a neural voice cannot past its limit.
    @ObservationIgnored private var pieceLimit = ReadAloudModel.defaultPieceLimit
    /// How often the voice has failed at each place, so a broken voice stops the reading
    /// instead of racing through the book in silence.
    @ObservationIgnored private var failures: [Int: Int] = [:]
    /// The state of the neural voices' model, asked when a neural voice fails, to tell a
    /// download that failed from text the voice could not speak.
    @ObservationIgnored private let voiceModelState: @MainActor () -> KokoroModel.State

    /// How many sentences are queued ahead, so there is no gap between them.
    private static let lookahead = 2
    /// How long a neural voice can read on while another app is in front. It makes its audio on
    /// the GPU, which iOS refuses to apps in the background, so this much is made ahead while the
    /// app is in front. When it runs out the voice waits for the app: another voice never
    /// takes its place.
    static let secondsAhead: Double = 15 * 60
    /// The most sentences that may be, which bounds the audio kept when they are very short.
    private static let mostAhead = 400

    /// About how many UTF-16 units a neural voice reads in `secondsAhead`.
    static func unitsAhead(isJapanese: Bool, rate: Float) -> Int {
        // At the normal rate, some 15 letters a second in English and 7 characters in Japanese.
        Int(secondsAhead * (isJapanese ? 7 : 15) * Double(0.5 + rate))
    }
    /// Short enough for a neural voice, which takes about 510 sounds at once: roughly one
    /// per letter in English, more in Japanese. A failure halves it.
    static let defaultPieceLimit = 240
    /// A kana is a sound or two and a kanji often more, so Japanese goes in shorter pieces.
    static let japanesePieceLimit = 120

    static func pieceLimit(for language: String) -> Int {
        JapaneseText.isJapanese(code: language) ? japanesePieceLimit : defaultPieceLimit
    }

    /// A range of Japanese text widened to the whole words it touches.
    static func wholeWords(covering range: Range<Int>, in string: NSString) -> Range<Int> {
        guard !range.isEmpty, range.upperBound <= string.length,
              let first = JapaneseText.wordRange(at: range.lowerBound, in: string), first.lowerBound < range.upperBound else {
            return range
        }
        var covered = first
        while covered.upperBound < range.upperBound,
              let next = JapaneseText.wordRange(at: covered.upperBound, in: string), next.lowerBound < range.upperBound {
            covered = covered.lowerBound..<next.upperBound
        }
        return covered
    }
    static let minimumPieceLimit = 40
    /// Times one place may fail before the reading stops.
    private static let failuresBeforeStopping = 3
    init(
        speaker: Speaker, session: PlaybackSession,
        voiceModelState: @escaping @MainActor () -> KokoroModel.State = { KokoroModel.shared.state },
        neuralVoicesCanRun: Bool = VoiceModelStatus.neuralVoicesCanRun,
        notifications: NotificationCenter = .default
    ) {
        self.notifications = notifications
        self.speaker = speaker
        self.session = session
        self.voiceModelState = voiceModelState
        self.neuralVoicesCanRun = neuralVoicesCanRun
        speaker.requestsPreparedAhead = Self.mostAhead
        // Sent as the device locks. Going to another app does not send it.
        lockObserver = notifications.addObserver(
            forName: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    isolated deinit {
        if let lockObserver { notifications.removeObserver(lockObserver) }
    }

    @ObservationIgnored private let notifications: NotificationCenter
    /// Stops the reading, playing or paused, when the device is locked.
    @ObservationIgnored private var lockObserver: (any NSObjectProtocol)?

    /// Keeps the screen from sleeping while a voice reads: left alone, the device would lock
    /// itself part-way through a page, which stops the reading.
    private func keepScreenAwake(_ awake: Bool) {
        UIApplication.shared.isIdleTimerDisabled = awake
    }

    /// False in the Simulator, where a system voice reads in place of a neural one.
    @ObservationIgnored private let neuralVoicesCanRun: Bool

    /// Starts reading from a place in the book. A reading already under way stops first
    /// and reports its place to whoever started it, not to these callbacks.
    /// - Parameters:
    ///   - onMove: Called as reading moves on, so the reader can follow. The flag is true
    ///     when the move was asked for, and the page may go back.
    ///   - onStop: Called once when this reading stops, with the place to save.
    func start(
        bookID: String, text: String, at offset: Int, language: String = "en", title: String, author: String,
        onMove: (@MainActor (Int, Bool) -> Void)? = nil, onStop: (@MainActor (Int) -> Void)? = nil
    ) {
        stop()
        // The speaker has one user at a time. Anything else speaking through it, such as
        // study mode in another window, gives way, and hears of it as a cancellation.
        speaker.stop()
        // A piece the voice cannot speak is read again smaller, not passed over.
        speaker.stopsWhenARequestFails = true
        pieceLimit = Self.pieceLimit(for: language)
        failures = [:]
        voiceProblem = nil
        self.onMove = onMove
        self.onStop = onStop
        self.bookID = bookID
        self.text = text
        self.language = language
        isJapanese = JapaneseText.isJapanese(code: language)
        self.offset = offset
        paragraphs = Self.paragraphs(in: text)
        guard paragraphs.contains(where: { $0.upperBound > offset }) else {
            self.bookID = nil
            speaker.stopsWhenARequestFails = false
            return
        }

        isActive = true
        keepScreenAwake(true)
        endedByLeaving = false
        readingID = UUID()
        session.onPlayWhenIdle = nil
        session.onNext = { [weak self] in self?.skipParagraph() }
        session.onPrevious = { [weak self] in self?.restartParagraph() }
        session.begin(NowPlaying(title: title, author: author.isEmpty ? nil : author, progress: progress))

        let events = speaker.events()
        listener = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
        queue(from: offset)
    }

    /// Moves reading to a word and carries on from there, playing even if it was paused.
    /// The word is marked at once, before the voice reaches it.
    func jump(to word: Range<Int>) {
        guard isActive else { return }
        seek(to: word.lowerBound)
        wordRange = word
    }

    func toggle() {
        guard isActive else { return }
        if speaker.isPaused {
            resume()
        } else {
            pause()
        }
    }

    /// Holds the voice where it is, keeping the place, until `resume()`.
    func pause() {
        guard isActive, !speaker.isPaused else { return }
        speaker.pause()
    }

    /// Carries on from where `pause()` held the voice.
    func resume() {
        guard isActive, speaker.isPaused else { return }
        speaker.resume()
    }

    /// Stops reading and reports the place reached.
    /// - Parameter leaving: True when the screen reading it is closing, rather than the reader
    ///   or a problem stopping it.
    func stop(leaving: Bool = false) {
        guard isActive else { return }
        endedByLeaving = leaving
        isActive = false
        keepScreenAwake(false)
        readingID = nil
        speaker.stopsWhenARequestFails = false
        listener?.cancel()
        listener = nil
        queued = [:]
        waitingSentences = []
        wordRange = nil
        sentenceRange = nil
        session.end()
        bookID = nil
        onStop?(offset)
    }

    private var progress: Double {
        text.isEmpty ? 0 : Double(offset) / Double(text.utf16.count)
    }

    // MARK: - Queue

    /// Queues speech from a place in the book: the rest of the sentence there, then the
    /// sentences after it.
    private func queue(from offset: Int) {
        guard let index = paragraphs.firstIndex(where: { $0.upperBound > offset }) else { return }
        waitingSentences = Self.pieces(in: text, range: paragraphs[index], limit: pieceLimit, language: language).filter { $0.upperBound > offset }
        nextParagraph = index + 1
        queuedRate = speaker.preferences.speechRate
        sentenceRange = waitingSentences.first
        fillQueue(from: offset)
    }

    /// Tops the speaker's queue up with the sentences that come next.
    /// - Parameter offset: Where in its sentence the first one starts, when part-way in.
    private func fillQueue(from offset: Int? = nil) {
        var offset = offset
        let unitsAhead = unitsToQueue
        var units = queued.values.reduce(0) { $0 + $1.range.count }
        while isActive, queued.count < 1 + Self.lookahead || (units < unitsAhead && queued.count < Self.mostAhead) {
            if waitingSentences.isEmpty {
                guard nextParagraph < paragraphs.count else { return }
                waitingSentences = Self.pieces(in: text, range: paragraphs[nextParagraph], limit: pieceLimit, language: language)
                nextParagraph += 1
                continue
            }
            let range = waitingSentences.removeFirst()
            let sentence = (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
            let start = max((offset ?? range.lowerBound) - range.lowerBound, 0)
            offset = nil
            let voice = VoiceModelStatus.systemVoiceWhereNeuralCannotRun(
                for: language, speaker: speaker, neuralVoicesCanRun: neuralVoicesCanRun)
            if let id = speaker.enqueue(sentence, language: language, voice: voice, startingAt: start, rate: queuedRate) {
                queued[id] = (range, range.lowerBound + start, voiceID(ofRequest: id))
                units += range.count
            }
        }
    }

    /// How much text to queue beyond the next few sentences: plenty for a neural voice that is
    /// ready to speak, and none for a system voice, which can read in the background.
    private var unitsToQueue: Int {
        guard neuralVoicesCanRun, voiceModelState() == .ready,
              speaker.defaultVoice(for: language)?.isNeural == true else { return 0 }
        return Self.unitsAhead(isJapanese: isJapanese, rate: queuedRate)
    }

    /// The speed everything queued is read at. A new speed waits for a new queue, so the two
    /// never mix.
    @ObservationIgnored private var queuedRate: Float = 0.5

    /// The voice the speaker settled on for a request when it was queued.
    private func voiceID(ofRequest id: UUID) -> String? {
        let request = speaker.current?.id == id ? speaker.current : speaker.pending.first { $0.id == id }
        return request?.voice?.id
    }

    /// The state of the model for the voice now speaking, or about to: a neural voice says
    /// nothing until its model has been downloaded.
    var voiceDownload: VoiceModelStatus {
        guard isActive, let request = speaker.current else { return .none }
        return VoiceModelStatus(voiceID: request.voice?.id, model: voiceModelState())
    }

    /// The reader chose another voice: it reads on from the word reached. What is queued was
    /// for the old one, and may be many minutes long. A paused reading stays paused.
    func voiceChanged() {
        guard isActive, speaker.current?.voice?.id != speaker.defaultVoice(for: language)?.id else { return }
        requeue()
    }

    /// The reader closed the voice and speed sheet: a new speed applies from the word reached.
    func speedSettled() {
        guard isActive, speaker.preferences.speechRate != queuedRate else { return }
        requeue()
    }

    private func requeue() {
        let wasPaused = speaker.isPaused
        seek(to: offset, jumped: false)
        if wasPaused { speaker.pause() }
    }

    /// Drops what is queued and reads on from a place in the book.
    /// - Parameter jumped: True when the reader asked for the move, so the page may go back.
    private func seek(to offset: Int, jumped: Bool = true) {
        guard isActive, paragraphs.contains(where: { $0.upperBound > offset }) else { return }
        speaker.stop()
        queued = [:]
        wordRange = nil
        move(to: offset, jumped: jumped)
        queue(from: offset)
    }

    /// The voice could not speak a piece. Rather than skip it, read it again in smaller
    /// pieces from where speaking it began, and stop there if the voice keeps failing.
    private func recover(from piece: Range<Int>, at start: Int, voiceID: String?) {
        failures[start, default: 0] += 1
        let attempts = failures[start, default: 0]
        // A neural voice whose model is not here fails because the download did. Trying
        // again starts another download, so stop and say why instead of going quiet.
        let download = VoiceModelStatus(voiceID: voiceID, model: voiceModelState())
        if case .failed(let message) = download {
            voiceProblem = bookID.map { VoiceProblem(bookID: $0, message: message) }
        } else if attempts >= Self.failuresBeforeStopping, download.isWaiting {
            voiceProblem = bookID.map { VoiceProblem(bookID: $0, message: VoiceModelStatus.unknownFailure) }
        }
        guard voiceProblem == nil, attempts < Self.failuresBeforeStopping else {
            // Nothing from here on was heard, so this is the place to save.
            offset = start
            stop()
            return
        }
        let remaining = piece.upperBound - start
        if remaining > Self.minimumPieceLimit {
            pieceLimit = max(Self.minimumPieceLimit, min(pieceLimit, remaining) / 2)
        }
        // Not a move the reader asked for, so the page does not turn back for it.
        seek(to: start, jumped: false)
    }

    /// Goes back to the start of the paragraph being read.
    private func restartParagraph() {
        guard let index = paragraphs.lastIndex(where: { $0.lowerBound <= offset }) else { return }
        seek(to: paragraphs[index].lowerBound)
    }

    /// Moves on to the next paragraph, or ends the reading from the last one.
    private func skipParagraph() {
        guard isActive else { return }
        if let next = paragraphs.first(where: { $0.lowerBound > offset }) {
            // Where it is queued already, what is before it is passed over and the rest kept:
            // with another app in front, a neural voice could not make it again.
            if let target = queued.first(where: { $0.value.from == next.lowerBound })?.key {
                queued = queued.filter { $0.value.from >= next.lowerBound }
                wordRange = nil
                sentenceRange = queued[target]?.range
                while let current = speaker.current, current.id != target { speaker.skip() }
                move(to: next.lowerBound, jumped: true)
                fillQueue()
                return
            }
            seek(to: next.lowerBound)
        } else {
            offset = text.utf16.count
            stop()
        }
    }

    private func handle(_ event: SpeechEvent) {
        guard isActive else { return }
        switch event {
        case .started(let request):
            guard let sentence = queued[request.id]?.range else { return }
            // A tap on a word plays on from it even when the reading was paused.
            keepScreenAwake(!speaker.isPaused)
            sentenceRange = sentence
            // A word marked by a tap stays marked until the voice reports its first word.
            move(to: sentence.lowerBound + request.startOffset)
        case .willSpeak(let id, let range):
            guard let start = queued[id]?.range.lowerBound else { return }
            let spoken = (start + range.lowerBound)..<(start + range.upperBound)
            // A Japanese voice reports stretches of its own choosing; the page marks whole
            // words, the same ones a tap finds.
            wordRange = isJapanese ? Self.wholeWords(covering: spoken, in: text as NSString) : spoken
            move(to: start + range.lowerBound)
        case .finished(let id):
            guard queued.removeValue(forKey: id) != nil else { return }
            wordRange = nil
            fillQueue()
        case .cancelled(let id):
            // Whatever this model cancels it forgets first, so a piece still queued here
            // is one the voice gave up on.
            guard let piece = queued[id] else { return }
            wordRange = nil
            recover(from: piece.range, at: piece.from, voiceID: piece.voiceID)
        case .queueFinished:
            // Nothing left to read: the end of the book.
            if queued.isEmpty, waitingSentences.isEmpty, nextParagraph >= paragraphs.count {
                offset = text.utf16.count
                stop()
            }
        case .paused:
            keepScreenAwake(false)
        case .resumed:
            keepScreenAwake(true)
        }
    }

    private func move(to newOffset: Int, jumped: Bool = false) {
        offset = newOffset
        onMove?(newOffset, jumped)
        session.update(progress: progress)
    }

    /// The UTF-16 range of each paragraph: runs of text separated by blank lines.
    static func paragraphs(in text: String) -> [Range<Int>] {
        let string = text as NSString
        var ranges: [Range<Int>] = []
        var location = 0
        let length = string.length
        while location < length {
            let separator = string.range(of: "\n\n", range: NSRange(location: location, length: length - location))
            let end = separator.location == NSNotFound ? length : separator.location
            if end > location {
                ranges.append(location..<end)
            }
            location = separator.location == NSNotFound ? length : separator.location + separator.length
        }
        return ranges
    }

    /// The sentences of part of a book in a language. Japanese is split by its own marks;
    /// see `JapaneseText.sentences`.
    static func sentences(in text: String, range: Range<Int>, language: String?) -> [Range<Int>] {
        guard JapaneseText.isJapanese(code: language) else { return sentences(in: text, range: range) }
        return JapaneseText.sentences(in: text as NSString, range: range)
    }

    /// The UTF-16 range of each sentence in part of a text, without the space after it.
    /// A part with no sentence to find is returned whole.
    static func sentences(in text: String, range: Range<Int>) -> [Range<Int>] {
        let string = text as NSString
        let spaces = CharacterSet.whitespacesAndNewlines
        var ranges: [Range<Int>] = []
        string.enumerateSubstrings(
            in: NSRange(location: range.lowerBound, length: range.count),
            options: [.bySentences, .substringNotRequired]
        ) { _, sentence, _, _ in
            var end = sentence.location + sentence.length
            while end > sentence.location,
                  let scalar = Unicode.Scalar(string.character(at: end - 1)), spaces.contains(scalar) {
                end -= 1
            }
            if end > sentence.location {
                ranges.append(sentence.location..<end)
            }
        }
        return ranges.isEmpty ? [range] : joiningFalseBreaks(ranges, in: string)
    }

    /// The sentences of part of a text, with any sentence longer than the limit split into
    /// pieces that are not.
    static func pieces(in text: String, range: Range<Int>, limit: Int, language: String? = nil) -> [Range<Int>] {
        let string = text as NSString
        return sentences(in: text, range: range, language: language).flatMap { pieces(of: $0, in: string, limit: limit) }
    }

    /// Splits a long sentence where a reader would pause: after a semicolon, colon or dash,
    /// else after a comma, else between words. Each piece leaves out the space after it.
    static func pieces(of sentence: Range<Int>, in string: NSString, limit: Int) -> [Range<Int>] {
        let limit = max(limit, 2)
        var pieces: [Range<Int>] = []
        var start = sentence.lowerBound
        while sentence.upperBound - start > limit {
            let end = breakPoint(in: string, from: start, limit: limit)
            pieces.append(start..<end)
            start = end
            while start < sentence.upperBound, isSpace(string.character(at: start)) {
                start += 1
            }
        }
        if start < sentence.upperBound {
            pieces.append(start..<sentence.upperBound)
        }
        return pieces
    }

    private static let clauseBreaks: Set<unichar> = Set(";:".utf16)
    private static let dashes: Set<unichar> = Set("—–；：".utf16)
    private static let commas: Set<unichar> = Set(",".utf16)
    private static let wideCommas: Set<unichar> = Set("、，".utf16)

    private static func isSpace(_ character: unichar) -> Bool {
        Unicode.Scalar(character).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
    }

    /// Where a piece starting at `start` should end: the best pause within `limit`
    /// characters that leaves the piece at least a third of the limit long.
    private static func breakPoint(in string: NSString, from start: Int, limit: Int) -> Int {
        let latest = start + limit
        let earliest = start + max(limit / 3, 1)
        func last(where isBreak: (Int) -> Bool) -> Int? {
            var end = latest
            while end > earliest {
                if isBreak(end) { return end }
                end -= 1
            }
            return nil
        }
        // `end` is where a piece would end: just after the character before it.
        let followedBySpace = { (end: Int) in end < string.length && isSpace(string.character(at: end)) }
        if let end = last(where: { clauseBreaks.contains(string.character(at: $0 - 1)) && followedBySpace($0) })
            ?? last(where: { dashes.contains(string.character(at: $0 - 1)) }) {
            return end
        }
        if let end = last(where: { commas.contains(string.character(at: $0 - 1)) && followedBySpace($0) })
            ?? last(where: { wideCommas.contains(string.character(at: $0 - 1)) }) {
            return end
        }
        if let end = last(where: { followedBySpace($0) && !isSpace(string.character(at: $0 - 1)) }) {
            return end
        }
        let cut = string.rangeOfComposedCharacterSequence(at: latest).location
        return cut > start ? cut : latest
    }

    /// Titles and abbreviations the sentence breaker takes for a sentence's end.
    static let abbreviations: Set<String> = [
        "mr.", "mrs.", "ms.", "dr.", "st.", "jr.", "sr.", "prof.", "rev.", "gen.", "col.", "capt.",
        "lt.", "sgt.", "messrs.", "mme.", "mlle.", "no.", "vs.", "etc.", "e.g.", "i.e.", "a.m.", "p.m.",
    ]

    /// Joins pieces the sentence breaker split where no sentence ends: after a title such as
    /// "Mr.", and before a piece that starts in lower case, as in `"Stop!" he said.`
    static func joiningFalseBreaks(_ ranges: [Range<Int>], in string: NSString) -> [Range<Int>] {
        var joined: [Range<Int>] = []
        for range in ranges {
            guard let last = joined.last else {
                joined.append(range)
                continue
            }
            let previous = string.substring(with: NSRange(location: last.lowerBound, length: last.count))
            let lastWord = previous.split(whereSeparator: \.isWhitespace).last.map { $0.lowercased() } ?? ""
            let next = string.substring(with: NSRange(location: range.lowerBound, length: range.count))
            let startsLower = next.first { $0.isLetter }?.isLowercase == true
            if abbreviations.contains(lastWord.trimmingCharacters(in: CharacterSet(charactersIn: "\"'“‘(["))) || startsLower {
                joined[joined.count - 1] = last.lowerBound..<range.upperBound
            } else {
                joined.append(range)
            }
        }
        return joined
    }
}
