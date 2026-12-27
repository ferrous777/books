import Foundation
import SpeechKit
import SpeechKitPlayback
import Testing
import UIKit
@testable import Books

/// A speech engine that makes no sound; the test decides when words and endings happen.
@MainActor
final class SilentEngine: SpeechEngine {
    private(set) var spoken: [SpeechEngineUtterance] = []
    /// What was spoken to the end.
    private(set) var finished: [String] = []
    private var handler: (@MainActor (SpeechEngineEvent) -> Void)?
    private(set) var isPaused = false
    /// Fails anything longer, as a neural voice fails past its limit.
    var failsLongerThan: Int?
    /// When true, an utterance is taken but not begun, as a neural voice waits for its model.
    var holdsStart = false
    /// Fails the utterance being held or spoken, as a voice whose model never came.
    func fail() {
        let handler = handler
        self.handler = nil
        handler?(.failed)
    }

    func speak(_ utterance: SpeechEngineUtterance, handler: @escaping @MainActor (SpeechEngineEvent) -> Void) {
        spoken.append(utterance)
        if let limit = failsLongerThan, utterance.text.utf16.count > limit {
            self.handler = nil
            Task { @MainActor in handler(.failed) }
            return
        }
        self.handler = handler
        isPaused = false
        if !holdsStart { handler(.started) }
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

    var isSpeaking: Bool { handler != nil }

    func finish() {
        let handler = handler
        if handler != nil, let last = spoken.last { finished.append(last.text) }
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
        model.start(bookID: "emma", text: Self.text, at: 6, title: "Test", author: "", onMove: { offset, _ in moves.append(offset) })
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

    @Test func lockingTheDeviceStopsTheReadingAndSavesThePlace() async {
        // Its own centre: other tests' readings run at the same time.
        let notifications = NotificationCenter()
        let model = ReadAloudModel(speaker: model.speaker, session: PlaybackSession(speaker: model.speaker, system: system), notifications: notifications)
        for isPaused in [false, true] {
            var saved: Int?
            model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "", onStop: { saved = $0 })
            await settle()
            if isPaused { model.pause() }
            notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
            #expect(model.isActive, "going to another app does not stop it")
            notifications.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification, object: nil)
            #expect(!model.isActive && model.speaker.current == nil)
            #expect(saved == model.offset)
            #expect(!model.endedByLeaving, "so no screen starts it again")
        }
    }

    @Test func aReadingEndedByItsScreenClosingSaysSo() {
        model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "")
        model.stop(leaving: true)
        #expect(model.endedByLeaving)
        model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "")
        #expect(!model.endedByLeaving)
        model.stop()
        #expect(!model.endedByLeaving, "stopped by the reader")
    }

    @Test func pauseAndResumeOnlyChangeWhatNeedsChanging() async {
        model.pause()
        #expect(!model.isActive, "pausing does nothing before reading starts")
        model.start(bookID: "emma", text: Self.text, at: 0, title: "Test", author: "")
        await settle()
        model.resume()
        #expect(model.isPlaying, "resuming while playing changes nothing")
        model.pause()
        model.pause()
        #expect(model.isActive)
        #expect(!model.isPlaying)
        model.resume()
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

    static let fish = "One fish. Two fish!  Red fish?\n\nBlue fish."

    @Test func splitsAParagraphIntoSentences() {
        let text = Self.fish
        let ranges = ReadAloudModel.sentences(in: text, range: 0..<30)
        #expect(ranges == [0..<9, 10..<19, 21..<30], "the space after a sentence is left out")
        #expect(ReadAloudModel.sentences(in: "   ", range: 0..<3) == [0..<3], "nothing to find comes back whole")
    }

    @Test func titlesAndQuotedSpeechStayInTheirSentence() {
        func sentences(_ text: String) -> [String] {
            ReadAloudModel.sentences(in: text, range: 0..<text.utf16.count).map { (text as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
        }
        #expect(sentences("Mr. Smith went to Washington. He met Dr. Jones at 3 p.m. today.")
                == ["Mr. Smith went to Washington.", "He met Dr. Jones at 3 p.m. today."])
        #expect(sentences(#"He said "Stop!" and left. Then it rained."#) == [#"He said "Stop!" and left."#, "Then it rained."])
        #expect(sentences("Mrs. Bennet was silent. Elizabeth laughed.") == ["Mrs. Bennet was silent.", "Elizabeth laughed."])
        #expect(sentences("吾輩は猫である。名前はまだ無い。") == ["吾輩は猫である。", "名前はまだ無い。"])
    }

    @Test func speaksASentenceAtATimeAndReportsIt() async {
        model.start(bookID: "fish", text: Self.fish, at: 0, title: "Test", author: "")
        #expect(model.sentenceRange == 0..<9, "known before the voice starts")
        await settle()
        #expect(engine.spoken.map(\.text) == ["One fish."])
        #expect(model.speaker.pending.map(\.text) == ["Two fish!", "Red fish?"])

        engine.finish()
        await settle()
        #expect(model.sentenceRange == 10..<19)
        #expect(model.sentenceRange(in: "fish") == 10..<19)
        #expect(model.sentenceRange(in: "other") == nil)
        #expect(model.offset == 10)

        engine.finish()
        await settle()
        engine.finish()
        await settle()
        #expect(engine.spoken.last?.text == "Blue fish.", "the next paragraph follows on")
        #expect(model.sentenceRange == 32..<42)
        model.stop()
        #expect(model.sentenceRange == nil)
    }

    @Test func startingInsideASentenceMarksAllOfIt() async {
        model.start(bookID: "fish", text: Self.fish, at: 14, title: "Test", author: "")
        await settle()
        #expect(engine.spoken.map(\.text) == ["fish!"])
        #expect(model.sentenceRange == 10..<19)
        #expect(model.offset == 14)
    }

    @Test func jumpingToAWordReadsOnFromIt() async {
        var moves: [Int] = []
        model.start(bookID: "fish", text: Self.fish, at: 0, title: "Test", author: "", onMove: { offset, _ in moves.append(offset) })
        await settle()

        model.jump(to: 25..<30)
        #expect(model.wordRange == 25..<30, "marked at once")
        #expect(model.offset == 25)
        #expect(moves.last == 25)
        await settle()
        #expect(engine.spoken.last?.text == "fish?")
        #expect(model.speaker.pending.map(\.text) == ["Blue fish."])
        #expect(model.sentenceRange == 21..<30)
        #expect(model.wordRange == 25..<30, "what was dropped does not clear the mark")
        #expect(model.isPlaying)

        engine.reachWord(0..<5)
        await settle()
        #expect(model.wordRange == 25..<30)

        // A tap while paused plays from the word.
        model.toggle()
        #expect(!model.isPlaying)
        model.jump(to: 0..<3)
        await settle()
        #expect(model.isPlaying)
        #expect(engine.spoken.last?.text == "One fish.")
        #expect(model.sentenceRange == 0..<9)
    }

    @Test func jumpingDoesNothingWhenNotReading() {
        model.jump(to: 0..<3)
        #expect(!model.isActive)
        #expect(model.wordRange == nil)
        #expect(engine.spoken.isEmpty)
    }

    @Test func skippingFromTheLastParagraphEndsTheReading() async {
        var stoppedAt: Int?
        model.start(bookID: "fish", text: Self.fish, at: 32, title: "Test", author: "", onStop: { stoppedAt = $0 })
        await settle()
        system.onCommand?(.next)
        await settle()
        #expect(!model.isActive)
        #expect(stoppedAt == Self.fish.utf16.count)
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

@MainActor
struct ReaderCursorTests {
    let size = CGSize(width: 340, height: 620)
    let style = PageStyle(fontSize: 18)

    @Test func aPointOnAWordFindsThatWord() throws {
        let text = "The quick brown fox jumps over the lazy dog, again and again and again, until the page has two lines."
        let layout = PageLayout(text: text, style: style, size: size)
        for word in FocusText.words(in: text) {
            let bands = layout.bands(for: word.range)
            #expect(!bands.isEmpty)
            for band in bands {
                // Bands are in Core Text's coordinates, which run up from the bottom.
                let point = CGPoint(x: band.midX, y: size.height - band.midY)
                let index = try #require(layout.characterIndex(at: point), "\(word.text)")
                #expect(word.range.contains(index), "\(word.text)")
            }
        }
        #expect(layout.bands(for: 0..<text.utf16.count).count > 1, "one band for each line")
        #expect(layout.characterIndex(at: CGPoint(x: -4, y: 10)) == nil)
        #expect(layout.characterIndex(at: CGPoint(x: 100, y: 600)) == nil, "below the last line")
        let the = try #require(layout.bands(for: 0..<3).first)
        let quick = try #require(layout.bands(for: 4..<9).first)
        let gap = CGPoint(x: (the.maxX + quick.minX) / 2, y: size.height - the.midY)
        let inGap = try #require(layout.characterIndex(at: gap), "a tap between words finds a word")
        #expect((0..<3).contains(inGap), "the word before the gap")
        let lastLine = try #require(layout.bands(for: 0..<text.utf16.count).first { $0.minY == layout.bands(for: 0..<text.utf16.count).map(\.minY).min() })
        let pastEnd = CGPoint(x: min(lastLine.maxX + 20, size.width - 1), y: size.height - lastLine.midY)
        if lastLine.maxX + 20 < size.width {
            let end = try #require(layout.characterIndex(at: pastEnd), "right of a short last line")
            #expect(text.utf16.count - 6..<text.utf16.count ~= end, "the line's last word")
        }
    }

    @Test func aJapaneseTapFindsOneWordNotTheWholeRun() {
        let text = "吾輩は猫である。名前はまだ無い。"
        let cat = (text as NSString).range(of: "猫").location
        let word = FocusText.wordRange(at: cat, in: text)
        #expect(word == cat..<(cat + 1), "\(String(describing: word))")
        let name = (text as NSString).range(of: "名前").location
        #expect(FocusText.wordRange(at: name + 1, in: text) == name..<(name + 2))
        #expect(FocusText.wordRange(at: 4, in: "The quick fox") == 4..<9, "spaced text is unchanged")
    }

    @Test func tappingAWordMovesTheCursorAndTheStartingPlace() async throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let library = LibraryStore(catalog: StubCatalog(), sync: LocalKeyValueSync(), defaults: defaults,
                                   directory: URL.temporaryDirectory.appending(path: name))
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: style, pageSize: size, pagesPerSpread: 1)
        await model.load()
        #expect(model.cursor == nil)
        #expect(model.startOffset == model.offset)

        model.turn(by: 1)
        let page = model.pages[1]
        let pageText = model.text(onPage: 1)
        let target = FocusText.words(in: pageText)[5]
        let band = try #require(PageLayout(text: pageText, style: style, size: size).bands(for: target.range).first)
        let word = try #require(model.word(at: CGPoint(x: band.midX, y: size.height - band.midY), onPage: 1))
        #expect(word == (page.lowerBound + target.range.lowerBound)..<(page.lowerBound + target.range.upperBound))
        #expect(model.word(at: CGPoint(x: -4, y: 10), onPage: 1) == nil)
        #expect(model.word(at: .zero, onPage: 9999) == nil)

        #expect(model.moveCursor(to: word.lowerBound + 1) == word)
        #expect(model.cursor == word)
        #expect(model.spread == 1)
        #expect(model.startOffset == word.lowerBound)
        #expect(library.book(id: entry.id)?.position == word.lowerBound)

        model.turn(by: 1)
        #expect(model.startOffset == model.pages[2].lowerBound, "off screen, the cursor does not pull reading back")
        #expect(model.cursor == word)

        // Where reading aloud stops: back to the cursor's page, on the next word.
        model.moveCursor(to: word.upperBound)
        #expect(model.spread == 1)
        #expect((model.cursor?.lowerBound ?? 0) > word.upperBound, "the word after")

        model.moveCursor(to: model.text.utf16.count)
        #expect(model.cursor == nil, "past the last word")
        defaults.removePersistentDomain(forName: name)
    }
}

struct FixedVoices: SystemVoiceProviding {
    let list: [SystemVoiceInfo]
    func voices() -> [SystemVoiceInfo] { list }

    static let samantha = SystemVoiceInfo(
        identifier: "com.apple.voice.compact.en-US.Samantha", name: "Samantha", language: "en-US", quality: .standard)
}

/// A reading model on a silent engine, speaking with a neural voice when asked.
@MainActor
private func readAloudModel(
    engine: SilentEngine, system: SilentPlaybackSystem, neural: Bool = false, voiceModel: KokoroModel.State = .ready,
    systemVoices: [SystemVoiceInfo] = []
) -> ReadAloudModel {
    let name = "BooksTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    let preferences = VoicePreferences(defaults: defaults)
    let voice = KokoroVoice(id: "kokoro:af_test", fileName: "af_test", displayName: "Test", isMale: false, locale: .englishUS)
    if neural {
        preferences.setVoiceIdentifier(voice.id, for: "en")
    }
    let speaker = Speaker(
        preferences: preferences,
        catalog: VoiceCatalog(systemVoices: FixedVoices(list: systemVoices), neuralVoices: [voice]),
        systemEngine: engine, neuralEngine: engine, audioSession: UnmanagedAudioSession())
    return ReadAloudModel(
        speaker: speaker, session: PlaybackSession(speaker: speaker, system: system), voiceModelState: { voiceModel }, neuralVoicesCanRun: true)
}

/// Long sentences, and a voice that cannot speak them whole.
@MainActor
struct LongSentenceTests {
    /// From The Picture of Dorian Gray, as the reader shows it: the second paragraph opens
    /// with a sentence of over 500 characters, which a neural voice cannot speak at once.
    static let dorian = """
        The studio was filled with the rich odour of roses, and when the light summer wind stirred amidst the trees of the garden, there came through the open door the heavy scent of the lilac, or the more delicate perfume of the pink-flowering thorn.

        From the corner of the divan of Persian saddle-bags on which he was lying, smoking, as was his custom, innumerable cigarettes, Lord Henry Wotton could just catch the gleam of the honey-sweet and honey-coloured blossoms of a laburnum, whose tremulous branches seemed hardly able to bear the burden of a beauty so flamelike as theirs; and now and then the fantastic shadows of birds in flight flitted across the long tussore-silk curtains that were stretched in front of the huge window, producing a kind of momentary Japanese effect, and making him think of those pallid, jade-faced painters of Tokyo who, through the medium of an art that is of necessity immobile, seek to convey the sense of swiftness and motion. The sullen murmur of the bees shouldering their way through the long unmown grass, or circling with monotonous insistence round the dusty gilt horns of the straggling woodbine, seemed to make the stillness more oppressive. The dim roar of London was like the bourdon note of a distant organ.
        """

    static let longSentence = "From the corner of the divan of Persian saddle-bags on which he was lying, smoking, as was his custom, innumerable cigarettes, Lord Henry Wotton could just catch the gleam of the honey-sweet and honey-coloured blossoms of a laburnum, whose tremulous branches seemed hardly able to bear the burden of a beauty so flamelike as theirs; and now and then the fantastic shadows of birds in flight flitted across the long tussore-silk curtains that were stretched in front of the huge window, producing a kind of momentary Japanese effect, and making him think of those pallid, jade-faced painters of Tokyo who, through the medium of an art that is of necessity immobile, seek to convey the sense of swiftness and motion."

    let engine = SilentEngine()
    let system = SilentPlaybackSystem()

    static func text(_ range: Range<Int>, in text: String = dorian) -> String {
        (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
    }

    /// Finishes whatever the engine is speaking until the reading ends.
    func readToTheEnd(_ model: ReadAloudModel) async {
        for _ in 0..<200 where model.isActive {
            await settle()
            if engine.isSpeaking { engine.finish() }
        }
        await settle()
    }

    @Test func theLongSentenceIsOneSentence() {
        let paragraphs = ReadAloudModel.paragraphs(in: Self.dorian)
        #expect(paragraphs.count == 2)
        let sentences = ReadAloudModel.sentences(in: Self.dorian, range: paragraphs[1]).map { Self.text($0) }
        #expect(sentences.first == Self.longSentence)
        #expect(sentences.dropFirst().first?.hasPrefix("The sullen murmur") == true)
        #expect(sentences.count == 3)
    }

    @Test func aLongSentenceIsSplitWhereAReaderWouldPause() throws {
        let paragraph = ReadAloudModel.paragraphs(in: Self.dorian)[1]
        let pieces = ReadAloudModel.pieces(in: Self.dorian, range: paragraph, limit: ReadAloudModel.defaultPieceLimit)
            .map { Self.text($0) }
        #expect(pieces.count > 3, "the long sentence is more than one piece")
        #expect(pieces.allSatisfy { $0.utf16.count <= ReadAloudModel.defaultPieceLimit })
        let sullen = try #require(pieces.firstIndex { $0.hasPrefix("The sullen murmur") })
        #expect(pieces[..<sullen].joined(separator: " ") == Self.longSentence, "nothing is left out or repeated")
        #expect(pieces[1].hasSuffix("theirs;"), "split after the semicolon")
        #expect(pieces[..<sullen].dropLast().allSatisfy { $0.hasSuffix(";") || $0.hasSuffix(",") }, "\(pieces)")

        // Short sentences are left alone.
        let fish = ReadAloudModel.pieces(in: ReadAloudTests.fish, range: 0..<30, limit: 240)
        #expect(fish == [0..<9, 10..<19, 21..<30])
    }

    @Test func withNoPauseALongSentenceSplitsBetweenWords() {
        let text = String(repeating: "word ", count: 40) + "end."
        let pieces = ReadAloudModel.pieces(in: text, range: 0..<text.utf16.count, limit: 50).map { Self.text($0, in: text) }
        #expect(pieces.allSatisfy { $0.utf16.count <= 50 && !$0.hasPrefix(" ") && !$0.hasSuffix(" ") })
        #expect(pieces.joined(separator: " ") == text)
        let unbroken = String(repeating: "a", count: 120)
        let cut = ReadAloudModel.pieces(in: unbroken, range: 0..<120, limit: 50)
        #expect(cut == [0..<50, 50..<100, 100..<120], "a run with no spaces is cut at the limit")
        let emoji = String(repeating: "👍", count: 40)
        let pieces2 = ReadAloudModel.pieces(in: emoji, range: 0..<emoji.utf16.count, limit: 25).map { Self.text($0, in: emoji) }
        #expect(pieces2.joined() == emoji, "a character is never cut in half")
        #expect(pieces2.allSatisfy { !$0.unicodeScalars.contains { $0.value == 0xFFFD } })
    }

    @Test func readsEveryWordFromTheThornToTheEnd() async {
        let model = readAloudModel(engine: engine, system: system)
        let thorn = (Self.dorian as NSString).range(of: "The studio").location
        model.start(bookID: "dorian", text: Self.dorian, at: thorn, title: "Dorian Gray", author: "Oscar Wilde")
        await readToTheEnd(model)
        let spoken = engine.finished.joined(separator: " ")
        #expect(spoken == Self.dorian.replacingOccurrences(of: "\n\n", with: " "))
    }

    /// The bug: a neural voice failed the long sentence and reading skipped to the next one.
    @Test func aVoiceThatFailsLongPiecesDoesNotSkipThem() async throws {
        engine.failsLongerThan = 120
        let model = readAloudModel(engine: engine, system: system, neural: true)
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "Oscar Wilde")
        await readToTheEnd(model)

        let spoken = engine.finished
        #expect(engine.spoken.contains { $0.text.utf16.count > 120 }, "the voice did fail")
        #expect(spoken.joined(separator: " ") == Self.dorian.replacingOccurrences(of: "\n\n", with: " "),
                "every word is spoken once, in order")
        let sullen = try #require(spoken.firstIndex { $0.hasPrefix("The sullen murmur") })
        #expect(spoken[sullen - 1].hasSuffix("swiftness and motion."))
        #expect(!model.isActive)
    }

    @Test func aVoiceThatFailsEverythingStopsInsteadOfRacingAhead() async {
        engine.failsLongerThan = 0
        var stoppedAt: Int?
        let model = readAloudModel(engine: engine, system: system, neural: true)
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "Oscar Wilde",
                    onStop: { stoppedAt = $0 })
        await readToTheEnd(model)
        #expect(!model.isActive)
        #expect(stoppedAt == 0, "the place stays where the voice failed")
        #expect(engine.spoken.count < 30)
    }

    /// Kokoro reports each word as its audio reaches it, as a system voice does.
    @Test func aNeuralVoiceMarksItsWordsAndMovesThePlace() async throws {
        let model = readAloudModel(engine: engine, system: system, neural: true)
        var moves: [(Int, Bool)] = []
        let start = (Self.dorian as NSString).range(of: "From the corner").location
        model.start(bookID: "dorian", text: Self.dorian, at: start, title: "Dorian Gray", author: "",
                    onMove: { moves.append(($0, $1)) })
        await settle()
        let piece = try #require(model.sentenceRange)
        #expect(engine.spoken.first?.voice?.isNeural == true)
        #expect(model.offset == start)
        #expect(model.wordRange == nil)

        // "corner" is 9 characters into the piece.
        engine.reachWord(9..<15)
        await settle()
        let word = try #require(model.wordRange)
        #expect(Self.text(word) == "corner")
        #expect(model.offset == start + 9)
        #expect(model.sentenceRange == piece, "the sentence stays marked around the word")
        #expect(moves.last?.1 == false, "an ordinary move, so the page only turns forward")

        engine.finish()
        await settle()
        #expect(model.wordRange == nil)
        #expect(model.sentenceRange?.lowerBound ?? 0 > piece.lowerBound)
    }

    /// A tap during a neural reading moves it, and words are still reported in book offsets.
    @Test func tappingAWordWithANeuralVoiceReadsOnFromIt() async throws {
        let model = readAloudModel(engine: engine, system: system, neural: true)
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "")
        await settle()
        let tap = (Self.dorian as NSString).range(of: "Lord Henry Wotton")
        model.jump(to: tap.location..<(tap.location + 4))
        await settle()

        #expect(model.offset == tap.location)
        #expect(model.wordRange == tap.location..<(tap.location + 4), "the tapped word is marked at once")
        let sentence = try #require(model.sentenceRange)
        #expect(sentence.contains(tap.location), "and its sentence")
        let spoken = try #require(engine.spoken.last)
        #expect(spoken.text.hasPrefix("Lord Henry Wotton"), "the voice is given the text from the tap")

        // The engine counts from where it began; the page gets the word's place in the book.
        engine.reachWord(5..<10)
        await settle()
        #expect(Self.text(try #require(model.wordRange)) == "Henry")
        #expect(model.offset == tap.location + 5)
    }

    /// A Japanese neural voice's words are estimates; the page marks the whole word.
    @Test func aJapaneseNeuralVoiceMarksWholeWords() async throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = VoicePreferences(defaults: defaults)
        let voice = KokoroVoice(id: "kokoro:jf_test", fileName: "jf_test", displayName: "Test", isMale: false)
        preferences.setVoiceIdentifier(voice.id, for: "ja")
        let speaker = Speaker(
            preferences: preferences,
            catalog: VoiceCatalog(systemVoices: ReadAloudTests.NoVoices(), neuralVoices: [voice]),
            systemEngine: engine, neuralEngine: engine, audioSession: UnmanagedAudioSession())
        let model = ReadAloudModel(
            speaker: speaker, session: PlaybackSession(speaker: speaker, system: system), voiceModelState: { .ready }, neuralVoicesCanRun: true)
        let text = "吾輩は猫である。名前はまだ無い。"
        model.start(bookID: "neko", text: text, at: 0, language: "ja", title: "吾輩は猫である", author: "夏目漱石")
        await settle()
        #expect(engine.spoken.first?.voice?.isNeural == true)

        // Half of 吾輩: the page marks the word a tap would find.
        engine.reachWord(0..<1)
        await settle()
        let word = try #require(model.wordRange)
        #expect(Self.text(word, in: text) == "吾輩")
        model.stop()
    }

    /// The model was not on the device and its download failed: the reading stops at once,
    /// where it was, and says why.
    @Test func aFailedVoiceDownloadStopsTheReadingAndSaysWhy() async {
        engine.failsLongerThan = 0
        var stoppedAt: Int?
        let model = readAloudModel(engine: engine, system: system, neural: true, voiceModel: .failed("The Internet connection appears to be offline."))
        model.start(bookID: "dorian", text: Self.dorian, at: 40, title: "Dorian Gray", author: "",
                    onStop: { stoppedAt = $0 })
        await readToTheEnd(model)
        #expect(!model.isActive)
        #expect(stoppedAt == 40)
        #expect(engine.spoken.count <= 3, "it does not keep asking a voice that is not there")
        #expect(model.voiceProblem(in: "dorian") == "The Internet connection appears to be offline.")
        #expect(model.voiceProblem(in: "emma") == nil, "another window's book is not told")

        // Starting again clears it.
        model.start(bookID: "dorian", text: Self.dorian, at: 40, title: "Dorian Gray", author: "")
        #expect(model.voiceProblem(in: "dorian") == nil)
        model.stop()
    }

    /// A retried download can be under way again by the time the failure is heard of.
    @Test func aVoiceWhoseModelNeverArrivesSaysSoWhenItGivesUp() async {
        engine.failsLongerThan = 0
        let model = readAloudModel(engine: engine, system: system, neural: true, voiceModel: .downloading(progress: 0))
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "")
        await readToTheEnd(model)
        #expect(!model.isActive)
        #expect(model.voiceProblem(in: "dorian") == VoiceModelStatus.unknownFailure)
    }

    /// A voice that fails with its model in place has some other trouble: no download to blame.
    @Test func aVoiceThatFailsWithItsModelInPlaceBlamesNoDownload() async {
        engine.failsLongerThan = 0
        let model = readAloudModel(engine: engine, system: system, neural: true)
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "")
        await readToTheEnd(model)
        #expect(!model.isActive)
        #expect(model.voiceProblem(in: "dorian") == nil)

        // Nor does a system voice, whatever the state of a model it does not use.
        let system = readAloudModel(engine: engine, system: self.system, voiceModel: .failed("offline"))
        system.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "")
        await readToTheEnd(system)
        #expect(system.voiceProblem(in: "dorian") == nil)
    }

    /// The footer follows the voice a waiting request was queued with, not the one chosen since.
    @Test func aReadingWaitingOnItsVoiceSaysSoWhateverIsChosenSince() async {
        engine.holdsStart = true
        let model = readAloudModel(engine: engine, system: system, neural: true, voiceModel: .downloading(progress: 0.3))
        #expect(model.voiceDownload == .none, "nothing is read yet")
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "")
        await settle()
        #expect(model.voiceDownload == .downloading(0.3))

        // Chosen without telling the model: the request already queued still waits.
        model.speaker.preferences.setVoiceIdentifier(nil, for: "en")
        #expect(model.voiceDownload == .downloading(0.3))

        // That request then fails: the download is still what stopped it.
        for _ in 0..<3 {
            engine.fail()
            await settle()
        }
        #expect(model.voiceDownload == .none)
    }

    /// Giving up on a voice that is still downloading starts the reading with the new one.
    @Test func choosingAnotherVoiceWhileWaitingReadsWithItAtOnce() async throws {
        engine.holdsStart = true
        let model = readAloudModel(
            engine: engine, system: system, neural: true, voiceModel: .downloading(progress: 0.3),
            systemVoices: [FixedVoices.samantha])
        let start = (Self.dorian as NSString).range(of: "Lord Henry Wotton").location
        model.start(bookID: "dorian", text: Self.dorian, at: start, title: "Dorian Gray", author: "")
        await settle()
        #expect(engine.spoken.last?.voice?.isNeural == true)

        engine.holdsStart = false
        model.speaker.preferences.setVoiceIdentifier(nil, for: "en")
        model.voiceChanged()
        await settle()
        let spoken = try #require(engine.spoken.last)
        #expect(spoken.voice?.isNeural == false, "the system voice reads")
        #expect(spoken.text.hasPrefix("Lord Henry Wotton"), "from the same place")
        #expect(model.isActive)
        #expect(model.offset == start)
        #expect(model.voiceDownload == .none)
        #expect(model.voiceProblem(in: "dorian") == nil, "dropping the waiting request is not a failure")
    }

    /// Minutes may be queued for the old voice, so the one chosen takes over at once.
    @Test func choosingAnotherVoiceWhileOneSpeaksReadsWithItAtOnce() async {
        let model = readAloudModel(engine: engine, system: system, neural: true, systemVoices: [FixedVoices.samantha])
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "")
        await settle()
        let asked = engine.spoken.count
        model.speaker.preferences.setVoiceIdentifier(nil, for: "en")
        model.voiceChanged()
        await settle()
        #expect(engine.spoken.count == asked + 1)
        #expect(engine.spoken.last?.voice?.isNeural == false)
        model.voiceChanged()
        await settle()
        #expect(engine.spoken.count == asked + 1, "nothing changed")

        // A new speed applies on closing the sheet, and a paused reading stays paused.
        model.pause()
        model.speaker.preferences.speechRate = 0.8
        model.speedSettled()
        await settle()
        #expect(engine.spoken.last?.rate == 0.8)
        #expect(!model.isPlaying && model.isActive)
        model.stop()
    }

    /// A sentence that ends while the speed is being chosen does not hide the new speed.
    @Test func aNewSpeedAppliesThoughSentencesEndWhileItIsChosen() async {
        let model = readAloudModel(
            engine: engine, system: system, neural: true, voiceModel: .ready, systemVoices: [FixedVoices.samantha])
        let text = Array(repeating: Self.dorian, count: 20).joined(separator: "\n\n")
        model.start(bookID: "dorian", text: text, at: 0, title: "Dorian Gray", author: "")
        await settle()
        model.speaker.preferences.speechRate = 0.9
        engine.finish()
        await settle()
        #expect(model.speaker.current?.rate == 0.5 && model.speaker.pending.allSatisfy { $0.rate == 0.5 })
        let place = model.offset
        model.speedSettled()
        #expect(model.offset == place)
        #expect(model.speaker.current?.rate == 0.9 && model.speaker.pending.allSatisfy { $0.rate == 0.9 })
        model.stop()
    }

    @Test func skippingAParagraphKeepsWhatIsQueuedAfterIt() async {
        let model = readAloudModel(
            engine: engine, system: system, neural: true, voiceModel: .ready, systemVoices: [FixedVoices.samantha])
        let text = Array(repeating: Self.dorian, count: 20).joined(separator: "\n\n")
        model.start(bookID: "dorian", text: text, at: 0, title: "Dorian Gray", author: "")
        await settle()
        let next = ReadAloudModel.paragraphs(in: text)[1].lowerBound
        let queued = Set(model.speaker.pending.map(\.id))
        model.session.onNext?()
        await settle()
        #expect(model.offset == next && model.isPlaying)
        #expect(model.speaker.current.map { queued.contains($0.id) } == true, "not queued afresh")
        #expect(model.sentenceRange?.lowerBound == next)
        model.stop()
    }

    @Test func aMissingVoiceIsNotReplacedByOneThatCannotRun() {
        let model = readAloudModel(engine: engine, system: system, systemVoices: [FixedVoices.samantha])
        let speaker = Speaker(
            preferences: model.speaker.preferences, catalog: model.speaker.catalog, systemEngine: engine,
            neuralEngine: engine, audioSession: UnmanagedAudioSession(),
            neuralModelIsReady: { VoiceModelStatus.neuralVoicesCanStandIn(modelIsReady: true, neuralVoicesCanRun: false) })
        speaker.preferences.setVoiceIdentifier("gone", for: "en")
        #expect(speaker.defaultVoice(for: "en")?.id == FixedVoices.samantha.id)
    }

    /// With another app in front nothing but the chosen voice speaks: minutes of it are queued.
    @Test func theChosenNeuralVoiceIsQueuedMinutesAheadAndNeverReplaced() async {
        let text = Array(repeating: Self.dorian, count: 60).joined(separator: "\n\n")
        let model = readAloudModel(
            engine: engine, system: system, neural: true, voiceModel: .ready, systemVoices: [FixedVoices.samantha])
        model.start(bookID: "dorian", text: text, at: 0, title: "Dorian Gray", author: "")
        await settle()
        let queued = model.speaker.pending.reduce(0) { $0 + $1.text.utf16.count }
        #expect(queued > ReadAloudModel.unitsAhead(isJapanese: false, rate: 0.5) * 9 / 10)

        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        for _ in 0..<5 {
            engine.finish()
            await settle()
        }
        NotificationCenter.default.post(name: UIApplication.didBecomeActiveNotification, object: nil)
        #expect(engine.spoken.allSatisfy { $0.voice?.isNeural == true })
        #expect(model.speaker.pending.allSatisfy { $0.voice?.isNeural == true })
        model.stop()

        // A system voice reads in the background, so it needs no more than the next few.
        model.speaker.preferences.setVoiceIdentifier(nil, for: "en")
        model.start(bookID: "dorian", text: text, at: 0, title: "Dorian Gray", author: "")
        #expect(model.speaker.pending.count == 2)
        model.stop()
    }

    /// The failure is laid to the voice the piece was queued with: a neural one here, though
    /// the reader has since chosen a system voice.
    @Test func aFailureIsLaidToTheVoiceThePieceWasQueuedWith() async {
        engine.holdsStart = true
        let model = readAloudModel(
            engine: engine, system: system, neural: true, voiceModel: .failed("offline"),
            systemVoices: [FixedVoices.samantha])
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "")
        await settle()
        model.speaker.preferences.setVoiceIdentifier(nil, for: "en")
        engine.fail()
        await settle()
        #expect(!model.isActive)
        #expect(model.voiceProblem(in: "dorian") == "offline")
    }

    /// And the other way about: a system voice's failure is not laid to a download, though
    /// the reader has since chosen a neural voice whose download failed.
    @Test func aSystemVoicesFailureIsNotLaidToADownload() async {
        engine.holdsStart = true
        let model = readAloudModel(
            engine: engine, system: system, voiceModel: .failed("offline"), systemVoices: [FixedVoices.samantha])
        model.start(bookID: "dorian", text: Self.dorian, at: 0, title: "Dorian Gray", author: "")
        await settle()
        model.speaker.preferences.setVoiceIdentifier("kokoro:af_test", for: "en")
        engine.fail()
        await settle()
        #expect(model.voiceProblem(in: "dorian") == nil)
        #expect(model.isActive, "it tries the piece again instead")
        model.stop()
    }

    /// A retry reads on from where speaking began, not from the start of the piece.
    @Test func aRetryAfterATapReadsOnlyFromTheTap() async throws {
        engine.failsLongerThan = 120
        let model = readAloudModel(engine: engine, system: system, neural: true)
        let tap = (Self.dorian as NSString).range(of: "Lord Henry Wotton").location
        model.start(bookID: "dorian", text: Self.dorian, at: tap, title: "Dorian Gray", author: "")
        await readToTheEnd(model)
        let rest = (Self.dorian as NSString).substring(from: tap).replacingOccurrences(of: "\n\n", with: " ")
        #expect(engine.finished.joined(separator: " ") == rest, "nothing before the tap is read")
    }

    @Test func aVoiceThatFailsAfterATapSavesTheTap() async {
        engine.failsLongerThan = 0
        var stoppedAt: Int?
        let model = readAloudModel(engine: engine, system: system, neural: true)
        let tap = (Self.dorian as NSString).range(of: "Lord Henry Wotton").location
        model.start(bookID: "dorian", text: Self.dorian, at: tap, title: "Dorian Gray", author: "",
                    onStop: { stoppedAt = $0 })
        await readToTheEnd(model)
        #expect(stoppedAt == tap, "the place saved is where the voice failed, not the piece's start")
    }

}

@MainActor
struct ReaderFollowDirectionTests {
    @Test func readingOnlyTurnsForwardUnlessTheReaderGoesBack() async throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let library = LibraryStore(catalog: StubCatalog(), sync: LocalKeyValueSync(), defaults: defaults,
                                   directory: URL.temporaryDirectory.appending(path: name))
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 340, height: 620), pagesPerSpread: 1)
        await model.load()
        try #require(model.pages.count > 3)

        // A sentence that runs onto the next page turns it when the voice gets there.
        model.follow(offset: model.pages[1].lowerBound - 3)
        #expect(model.spread == 0)
        model.follow(offset: model.pages[1].lowerBound + 2)
        #expect(model.spread == 1)

        // The reader turned the page first: the voice reaching it takes no extra turn.
        model.turn(by: 1)
        #expect(model.spread == 2)
        model.follow(offset: model.pages[1].lowerBound + 40)
        #expect(model.spread == 2, "reading does not pull the page back")
        model.follow(offset: model.pages[2].lowerBound + 1)
        #expect(model.spread == 2, "nor turn again on reaching the page already showing")
        model.follow(offset: model.pages[3].lowerBound)
        #expect(model.spread == 3)

        // Going back on purpose, as the lock screen's back button does, is followed.
        model.follow(offset: model.pages[1].lowerBound, allowingBack: true)
        #expect(model.spread == 1)
        defaults.removePersistentDomain(forName: name)
    }
}

struct VoiceModelStatusTests {
    @Test func aSystemVoiceNeedsNoModel() {
        #expect(VoiceModelStatus(voiceID: nil, model: .notDownloaded) == .none)
        #expect(VoiceModelStatus(voiceID: "com.apple.voice.premium.en-GB.Serena", model: .failed("offline")) == .none)
        #expect(VoiceModelStatus.none.message == nil)
        #expect(!VoiceModelStatus.none.isWaiting)
    }

    @Test func aNeuralVoiceFollowsItsModel() {
        let id = "kokoro:af_heart"
        #expect(VoiceModelStatus(voiceID: id, model: .notDownloaded) == .notDownloaded)
        #expect(VoiceModelStatus(voiceID: id, model: .downloading(progress: 0.42)) == .downloading(0.42))
        #expect(VoiceModelStatus(voiceID: id, model: .ready) == .ready)
        #expect(VoiceModelStatus(voiceID: id, model: .failed("offline")) == .failed("offline"))
    }

    @Test func aReadingWaitsOnlyWhileTheModelIsOnItsWay() {
        #expect(VoiceModelStatus.notDownloaded.isWaiting)
        #expect(VoiceModelStatus.downloading(0.5).isWaiting)
        #expect(!VoiceModelStatus.ready.isWaiting)
        #expect(!VoiceModelStatus.failed("offline").isWaiting)
    }

    @Test func theReaderIsToldTheSizeTheProgressAndTheReason() {
        #expect(VoiceModelStatus.notDownloaded.message?.contains("327 MB") == true)
        #expect(VoiceModelStatus.downloading(0.42).message?.contains("42") == true)
        #expect(VoiceModelStatus.failed("offline").message == "offline")
    }

    @Test func progressStaysInRangeAndAFailureAlwaysHasAReason() {
        #expect(VoiceModelStatus(voiceID: "kokoro:jf_alpha", model: .downloading(progress: 1.2)) == .downloading(1))
        #expect(VoiceModelStatus(voiceID: "kokoro:jf_alpha", model: .downloading(progress: -1)) == .downloading(0))
        #expect(VoiceModelStatus(voiceID: "kokoro:jf_alpha", model: .failed("")) == .failed(VoiceModelStatus.unknownFailure))
    }
}

/// Study mode has no place to show a download, so it never waits on one.
@MainActor
struct StudyVoiceTests {
    let engine = SilentEngine()
    static let text = "It was the best of times. It was the worst of times."

    func speaker(systemVoices: [SystemVoiceInfo] = [FixedVoices.samantha]) -> Speaker {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let preferences = VoicePreferences(defaults: defaults)
        let voice = KokoroVoice(id: "kokoro:af_test", fileName: "af_test", displayName: "Test", isMale: false, locale: .englishUS)
        preferences.setVoiceIdentifier(voice.id, for: "en")
        return Speaker(
            preferences: preferences,
            catalog: VoiceCatalog(systemVoices: FixedVoices(list: systemVoices), neuralVoices: [voice]),
            systemEngine: engine, neuralEngine: engine, audioSession: UnmanagedAudioSession())
    }

    func study(_ speaker: Speaker, voiceModel: @escaping @MainActor () -> KokoroModel.State) -> StudyModel {
        StudyModel(
            bookID: "OL1W", speaker: speaker,
            store: LessonStore(directory: URL.temporaryDirectory.appending(path: "BooksTests-\(UUID().uuidString)")),
            teacher: { language, _ in StudyModelTests.teacherWithIntelligenceOff(language) },
            voiceModelState: voiceModel, neuralVoicesCanRun: true)
    }

    @Test func whereNeuralVoicesCannotRunASystemVoiceAlwaysReads() async {
        let speaker = speaker()
        #expect(VoiceModelStatus.standIn(for: "en", speaker: speaker, model: { .ready }, neuralVoicesCanRun: false)?.isNeural == false)
        #expect(VoiceModelStatus.systemVoiceWhereNeuralCannotRun(for: "en", speaker: speaker, neuralVoicesCanRun: false)?.isNeural == false)
        #expect(VoiceModelStatus.systemVoiceWhereNeuralCannotRun(for: "en", speaker: speaker, neuralVoicesCanRun: true) == nil)
        speaker.preferences.setVoiceIdentifier(nil, for: "en")
        #expect(VoiceModelStatus.systemVoiceWhereNeuralCannotRun(for: "en", speaker: speaker, neuralVoicesCanRun: false) == nil,
                "a system voice already saved speaks as it is")
    }

    @Test func aSystemVoiceStandsInWhileTheNeuralModelIsMissing() async {
        let speaker = speaker()
        #expect(VoiceModelStatus.standIn(for: "en", speaker: speaker, model: { .failed("offline") }, neuralVoicesCanRun: true)?.isNeural == false)
        #expect(VoiceModelStatus.standIn(for: "en", speaker: speaker, model: { .notDownloaded }, neuralVoicesCanRun: true)?.isNeural == false)
        #expect(VoiceModelStatus.standIn(for: "en", speaker: speaker, model: { .downloading(progress: 0.5) }, neuralVoicesCanRun: true)?.isNeural == false)
        #expect(VoiceModelStatus.standIn(for: "en", speaker: speaker, model: { .ready }, neuralVoicesCanRun: true) == nil, "the saved voice speaks")
        speaker.preferences.setVoiceIdentifier(nil, for: "en")
        #expect(VoiceModelStatus.standIn(for: "en", speaker: speaker, model: { .failed("offline") }, neuralVoicesCanRun: true) == nil)
        #expect(VoiceModelStatus.standIn(for: "en", speaker: self.speaker(systemVoices: []), model: { .failed("offline") }) == nil,
                "with no other voice there is nothing to stand in")
    }

    /// Two sentences running with the download failed, then the neural voice once it is here.
    @Test func studyModeSpeaksEachSentenceWithoutTheModelAndUsesItOnceReady() async {
        let speaker = speaker()
        var state = KokoroModel.State.failed("offline")
        let model = study(speaker) { state }
        model.load(text: Self.text, at: 0)
        await settle()
        #expect(engine.spoken.count == 1)
        #expect(engine.spoken.last?.voice?.isNeural == false, "a system voice reads the first sentence")
        #expect(model.isSpeaking)
        engine.finish()
        await settle()
        #expect(model.hasHeard, "because it was heard, not because the voice gave up")

        model.next()
        await settle()
        #expect(engine.spoken.count == 2)
        #expect(engine.spoken.last?.voice?.isNeural == false, "and the second")
        #expect(speaker.preferences.voiceIdentifier(for: "en") == "kokoro:af_test", "the reader's choice is kept")

        state = .ready
        model.speak()
        await settle()
        #expect(engine.spoken.last?.voice?.isNeural == true, "the neural voice is back once its model is here")
        model.close()
    }
}
