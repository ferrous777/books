import Foundation
import Observation
import SpeechKit
import SpeechKitPlayback

/// Reads a book aloud from the reader's place, a sentence at a time, and reports the
/// sentence and word being spoken so the page can highlight them and turn itself.
@MainActor
@Observable
final class ReadAloudModel {
    /// True from `start` until `stop` or the end of the book, whether playing or paused.
    private(set) var isActive = false
    /// The word being spoken, as a UTF-16 range in the book. `nil` between words, and for
    /// neural voices, which report no word positions.
    private(set) var wordRange: Range<Int>?
    /// The sentence being spoken, as a UTF-16 range in the book. Known for every voice,
    /// because each sentence is handed to the speaker on its own.
    private(set) var sentenceRange: Range<Int>?
    /// The book being read, so a second window showing another book ignores this reading.
    private(set) var bookID: String?
    /// Where reading aloud has got to in the book.
    private(set) var offset = 0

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
    /// Called as reading moves on, so the reader can follow.
    @ObservationIgnored private var onMove: (@MainActor (Int) -> Void)?
    /// Called once when reading stops, with the place to save.
    @ObservationIgnored private var onStop: (@MainActor (Int) -> Void)?

    @ObservationIgnored private let session: PlaybackSession
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var language = "en"
    @ObservationIgnored private var paragraphs: [Range<Int>] = []
    /// Index of the next paragraph to split into sentences.
    @ObservationIgnored private var nextParagraph = 0
    /// Sentences of the paragraphs already opened that are still to be handed to the speaker.
    @ObservationIgnored private var waitingSentences: [Range<Int>] = []
    /// The sentence each queued request speaks, as a range in the book.
    @ObservationIgnored private var queued: [UUID: Range<Int>] = [:]
    @ObservationIgnored private var listener: Task<Void, Never>?

    /// How many sentences are queued ahead, so there is no gap between them.
    private static let lookahead = 2

    init(speaker: Speaker, session: PlaybackSession) {
        self.speaker = speaker
        self.session = session
    }

    /// Starts reading from a place in the book. A reading already under way stops first
    /// and reports its place to whoever started it, not to these callbacks.
    /// - Parameters:
    ///   - onMove: Called as reading moves on, so the reader can follow.
    ///   - onStop: Called once when this reading stops, with the place to save.
    func start(
        bookID: String, text: String, at offset: Int, language: String = "en", title: String, author: String,
        onMove: (@MainActor (Int) -> Void)? = nil, onStop: (@MainActor (Int) -> Void)? = nil
    ) {
        stop()
        self.onMove = onMove
        self.onStop = onStop
        self.bookID = bookID
        self.text = text
        self.language = language
        self.offset = offset
        paragraphs = Self.paragraphs(in: text)
        guard paragraphs.contains(where: { $0.upperBound > offset }) else {
            self.bookID = nil
            return
        }

        isActive = true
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
            speaker.resume()
        } else {
            speaker.pause()
        }
    }

    /// Stops reading and reports the place reached.
    func stop() {
        guard isActive else { return }
        isActive = false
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
        waitingSentences = Self.sentences(in: text, range: paragraphs[index]).filter { $0.upperBound > offset }
        nextParagraph = index + 1
        sentenceRange = waitingSentences.first
        fillQueue(from: offset)
    }

    /// Tops the speaker's queue up with the sentences that come next.
    /// - Parameter offset: Where in its sentence the first one starts, when part-way in.
    private func fillQueue(from offset: Int? = nil) {
        var offset = offset
        while isActive, queued.count < 1 + Self.lookahead {
            if waitingSentences.isEmpty {
                guard nextParagraph < paragraphs.count else { return }
                waitingSentences = Self.sentences(in: text, range: paragraphs[nextParagraph])
                nextParagraph += 1
                continue
            }
            let range = waitingSentences.removeFirst()
            let sentence = (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
            let start = max((offset ?? range.lowerBound) - range.lowerBound, 0)
            offset = nil
            if let id = speaker.enqueue(sentence, language: language, startingAt: start) {
                queued[id] = range
            }
        }
    }

    /// Drops what is queued and reads on from a place in the book.
    private func seek(to offset: Int) {
        guard isActive, paragraphs.contains(where: { $0.upperBound > offset }) else { return }
        speaker.stop()
        queued = [:]
        wordRange = nil
        move(to: offset)
        queue(from: offset)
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
            guard let sentence = queued[request.id] else { return }
            sentenceRange = sentence
            // Neural voices report no words, so a word marked by a tap would stay marked for the
            // whole sentence; the sentence band shows the place instead.
            if request.voice?.isNeural == true { wordRange = nil }
            move(to: sentence.lowerBound + request.startOffset)
        case .willSpeak(let id, let range):
            guard let start = queued[id]?.lowerBound else { return }
            wordRange = (start + range.lowerBound)..<(start + range.upperBound)
            move(to: start + range.lowerBound)
        case .finished(let id), .cancelled(let id):
            guard queued.removeValue(forKey: id) != nil else { return }
            wordRange = nil
            fillQueue()
        case .queueFinished:
            // Nothing left to read: the end of the book.
            if queued.isEmpty, waitingSentences.isEmpty, nextParagraph >= paragraphs.count {
                offset = text.utf16.count
                stop()
            }
        case .paused, .resumed:
            break
        }
    }

    private func move(to newOffset: Int) {
        offset = newOffset
        onMove?(newOffset)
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
