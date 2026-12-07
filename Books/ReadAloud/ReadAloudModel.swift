import Foundation
import Observation
import SpeechKit
import SpeechKitPlayback

/// Reads a book aloud from the reader's place, a paragraph at a time, and reports the
/// word being spoken so the page can highlight it and turn itself.
@MainActor
@Observable
final class ReadAloudModel {
    /// True from `start` until `stop` or the end of the book, whether playing or paused.
    private(set) var isActive = false
    /// The word being spoken, as a UTF-16 range in the book. `nil` between words, and for
    /// neural voices, which report no word positions.
    private(set) var wordRange: Range<Int>?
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

    let speaker: Speaker
    /// Called as reading moves on, so the reader can follow.
    @ObservationIgnored private var onMove: (@MainActor (Int) -> Void)?
    /// Called once when reading stops, with the place to save.
    @ObservationIgnored private var onStop: (@MainActor (Int) -> Void)?

    @ObservationIgnored private let session: PlaybackSession
    @ObservationIgnored private var text = ""
    @ObservationIgnored private var language = "en"
    @ObservationIgnored private var paragraphs: [Range<Int>] = []
    /// Index of the next paragraph to hand to the speaker.
    @ObservationIgnored private var nextParagraph = 0
    /// Where each queued request's text starts in the book.
    @ObservationIgnored private var starts: [UUID: Int] = [:]
    @ObservationIgnored private var listener: Task<Void, Never>?

    /// How many paragraphs are queued ahead, so there is no gap between them.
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
        guard let first = paragraphs.firstIndex(where: { $0.upperBound > offset }) else {
            self.bookID = nil
            return
        }

        isActive = true
        nextParagraph = first
        session.onPlayWhenIdle = nil
        session.onNext = { [weak self] in self?.speaker.skip() }
        session.onPrevious = { [weak self] in self?.restartParagraph() }
        session.begin(NowPlaying(title: title, author: author.isEmpty ? nil : author, progress: progress))

        let events = speaker.events()
        listener = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
        enqueueParagraph(startingAt: max(offset - paragraphs[first].lowerBound, 0))
        fillQueue()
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
        starts = [:]
        wordRange = nil
        session.end()
        bookID = nil
        onStop?(offset)
    }

    private var progress: Double {
        text.isEmpty ? 0 : Double(offset) / Double(text.utf16.count)
    }

    // MARK: - Queue

    private func fillQueue() {
        while isActive, starts.count < 1 + Self.lookahead, nextParagraph < paragraphs.count {
            enqueueParagraph(startingAt: 0)
        }
    }

    private func enqueueParagraph(startingAt relativeOffset: Int) {
        let range = paragraphs[nextParagraph]
        nextParagraph += 1
        let paragraph = (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
        if let id = speaker.enqueue(paragraph, language: language, startingAt: relativeOffset) {
            starts[id] = range.lowerBound
        }
    }

    /// Goes back to the start of the paragraph being read.
    private func restartParagraph() {
        guard isActive, let index = paragraphs.lastIndex(where: { $0.lowerBound <= offset }) else { return }
        speaker.stop()
        starts = [:]
        nextParagraph = index
        fillQueue()
    }

    private func handle(_ event: SpeechEvent) {
        guard isActive else { return }
        switch event {
        case .started(let request):
            guard let start = starts[request.id] else { return }
            move(to: start + request.startOffset)
        case .willSpeak(let id, let range):
            guard let start = starts[id] else { return }
            wordRange = (start + range.lowerBound)..<(start + range.upperBound)
            move(to: start + range.lowerBound)
        case .finished(let id), .cancelled(let id):
            guard starts.removeValue(forKey: id) != nil else { return }
            wordRange = nil
            fillQueue()
        case .queueFinished:
            // Nothing left to read: the end of the book.
            if starts.isEmpty, nextParagraph >= paragraphs.count {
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
}
