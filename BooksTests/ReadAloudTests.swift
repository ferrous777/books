import Foundation
import SpeechKit
import SpeechKitPlayback
import Testing
@testable import Books

/// A speech engine that makes no sound; the test decides when words and endings happen.
@MainActor
final class SilentEngine: SpeechEngine {
    private(set) var spoken: [SpeechEngineUtterance] = []
    private var handler: (@MainActor (SpeechEngineEvent) -> Void)?
    private(set) var isPaused = false

    func speak(_ utterance: SpeechEngineUtterance, handler: @escaping @MainActor (SpeechEngineEvent) -> Void) {
        spoken.append(utterance)
        self.handler = handler
        isPaused = false
        handler(.started)
    }

    func pause() -> Bool {
        guard handler != nil, !isPaused else { return false }
        isPaused = true
        return true
    }

    func resume() -> Bool {
        guard isPaused else { return false }
        isPaused = false
        return true
    }

    func stop() {
        handler = nil
        isPaused = false
    }

    func reachWord(_ range: Range<Int>) {
        handler?(.willSpeak(range))
    }

    func finish() {
        let handler = handler
        self.handler = nil
        handler?(.finished)
    }
}

@MainActor
final class SilentPlaybackSystem: PlaybackSystem {
    var shown: [NowPlaying?] = []
    var isActive = false
    var onCommand: (@MainActor (RemoteCommand) -> Void)?
    var onDisturbance: (@MainActor (PlaybackDisturbance) -> Void)?

    func activate() { isActive = true }
    func deactivate() { isActive = false }
    func show(_ nowPlaying: NowPlaying?, isPlaying: Bool) { shown.append(nowPlaying) }
}

/// Lets queued speech events reach their listeners.
@MainActor
private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

@MainActor
struct ReadAloudTests {
    static let text = "First paragraph here.\n\nSecond one is short.\n\nThird.\n\nFourth and last."

    let engine = SilentEngine()
    let system = SilentPlaybackSystem()
    let model: ReadAloudModel

    init() {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let speaker = Speaker(
            preferences: VoicePreferences(defaults: defaults),
            catalog: VoiceCatalog(systemVoices: NoVoices(), neuralVoices: []),
            systemEngine: engine, neuralEngine: engine, audioSession: UnmanagedAudioSession())
        model = ReadAloudModel(speaker: speaker, session: PlaybackSession(speaker: speaker, system: system))
    }

    struct NoVoices: SystemVoiceProviding {
        func voices() -> [SystemVoiceInfo] { [] }
    }

    @Test func splitsParagraphsAtBlankLines() {
        let ranges = ReadAloudModel.paragraphs(in: Self.text)
        let parts = ranges.map { (Self.text as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
        #expect(parts == ["First paragraph here.", "Second one is short.", "Third.", "Fourth and last."])
        #expect(ReadAloudModel.paragraphs(in: "").isEmpty)
        #expect(ReadAloudModel.paragraphs(in: "\n\n\n\nOnly\n\n").count == 1)
    }

    @Test func startsMidParagraphAndQueuesAhead() async {
        model.start(bookID: "emma", text: Self.text, at: 6, title: "Test", author: "Someone")
        await settle()

        #expect(model.isActive)
        #expect(model.isPlaying)
        #expect(engine.spoken.map(\.text) == ["paragraph here."])
        #expect(model.speaker.pending.map(\.text) == ["Second one is short.", "Third."])
        #expect(model.offset == 6)
        #expect(system.isActive)
        #expect(system.shown.last??.title == "Test")
        #expect(system.shown.last??.author == "Someone")
    }

    @Test func wordsAreReportedInBookOffsets() async {
        var moves: [Int] = []
        model.start(bookID: "emma", text: Self.text, at: 6, title: "Test", author: "", onMove: { moves.append($0) })
        await settle()

        engine.reachWord(10..<14)
        await settle()
        #expect(model.wordRange == 16..<20)
        #expect((Self.text as NSString).substring(with: NSRange(location: 16, length: 4)) == "here")
        #expect(model.offset == 16)
        #expect(moves.last == 16)

        engine.finish()
        await settle()
        #expect(model.wordRange == nil)
        engine.reachWord(0..<6)
        await settle()
        #expect(model.wordRange == 23..<29, "the second paragraph starts at 23")
        #expect(system.shown.last??.author == nil, "an empty author is left off the lock screen")
    }

    @Test func readsToTheEndThenStops() async {
        var stoppedAt: Int?
        model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "", onStop: { stoppedAt = $0 })
        await settle()

        for _ in 0..<4 {
            engine.finish()
            await settle()
        }
        #expect(engine.spoken.map(\.text) == ["First paragraph here.", "Second one is short.", "Third.", "Fourth and last."])
        #expect(!model.isActive)
        #expect(stoppedAt == Self.text.utf16.count)
        #expect(!system.isActive)
    }

    @Test func stoppingReportsThePlaceReached() async {
        var stoppedAt: Int?
        model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "", onStop: { stoppedAt = $0 })
        await settle()
        engine.finish()
        await settle()
        engine.reachWord(7..<10)
        await settle()

        model.stop()
        #expect(stoppedAt == 30)
        #expect(!model.isActive)
        #expect(model.wordRange == nil)
        #expect(model.speaker.current == nil)
        model.stop()
        #expect(stoppedAt == 30)
    }

    @Test func pausesAndResumes() async {
        model.toggle()
        #expect(!model.isActive, "toggling does nothing before reading starts")
        model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "")
        await settle()
        model.toggle()
        #expect(model.isActive)
        #expect(!model.isPlaying)
        model.toggle()
        #expect(model.isPlaying)
    }

    @Test func theLockScreenCanSkipAndGoBack() async {
        model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "")
        await settle()
        system.onCommand?(.next)
        await settle()
        #expect(engine.spoken.last?.text == "Second one is short.")
        engine.reachWord(7..<10)
        await settle()

        system.onCommand?(.previous)
        await settle()
        #expect(engine.spoken.last?.text == "Second one is short.", "previous restarts the paragraph being read")
        #expect(engine.spoken.count == 3)
    }

    @Test func aReadingBelongsToOneBook() async {
        var emmaStoppedAt: Int?
        var persuasionStoppedAt: Int?
        model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "", onStop: { emmaStoppedAt = $0 })
        await settle()
        engine.reachWord(0..<5)
        await settle()
        #expect(model.isReading("emma"))
        #expect(!model.isReading("persuasion"))
        #expect(model.wordRange(in: "emma") == 0..<5)
        #expect(model.wordRange(in: "persuasion") == nil)

        // Starting another book, as a second window does, ends the first reading and
        // reports its place to the first book, not the new one.
        model.start(
            bookID: "persuasion", text: Self.text, at: 23, title: "Other", author: "",
            onStop: { persuasionStoppedAt = $0 })
        await settle()
        #expect(emmaStoppedAt == 0)
        #expect(persuasionStoppedAt == nil, "the first book's place is not saved into the second")
        #expect(model.isReading("persuasion"))
        #expect(!model.isReading("emma"))
        model.stop()
        #expect(persuasionStoppedAt == 23)
        #expect(model.bookID == nil)
    }

    @Test func startingPastTheEndDoesNothing() {
        model.start(bookID: "emma", text: Self.text, at: 9999, title: "Test", author: "")
        #expect(!model.isActive)
        #expect(engine.spoken.isEmpty)
    }
}

@MainActor
struct ReaderFollowTests {
    @Test func followsReadingAcrossPagesAndMapsTheWordOntoThePage() async throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let library = LibraryStore(catalog: StubCatalog(), sync: LocalKeyValueSync(), defaults: defaults,
                                   directory: URL.temporaryDirectory.appending(path: name))
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 340, height: 620), pagesPerSpread: 1)
        await model.load()

        let second = model.pages[1]
        model.follow(offset: second.lowerBound + 5)
        #expect(model.spread == 1)
        model.follow(offset: second.lowerBound + 9)
        #expect(model.spread == 1)

        let word = (second.lowerBound + 5)..<(second.lowerBound + 9)
        #expect(model.range(word, onPage: 1) == 5..<9)
        #expect(model.range(word, onPage: 0) == nil)
        #expect(model.range(nil, onPage: 1) == nil)
        // A word split across a page break shows its part on each page.
        let split = (second.lowerBound - 2)..<(second.lowerBound + 3)
        #expect(model.range(split, onPage: 1) == 0..<3)
        defaults.removePersistentDomain(forName: name)
    }
}
