import Foundation
import Observation

/// Focus mode for one book: shows a word or short phrase at a time in a fixed spot, so
/// the eye never moves. Speed and phrase length can change while it plays.
@MainActor
@Observable
final class FocusModel {
    static let speeds: ClosedRange<Int> = 100...900
    static let speedStep = 25
    static let phraseLengths: ClosedRange<Int> = 1...4

    private(set) var words: [FocusWord] = []
    /// Index of the first word on screen.
    private(set) var index = 0
    private(set) var isPlaying = false

    private(set) var wordsPerMinute: Int
    /// How many words flash together.
    private(set) var phraseLength: Int

    @ObservationIgnored private var player: Task<Void, Never>?
    /// True once playback has run through the last phrase, until the reader moves.
    @ObservationIgnored private var hasFinished = false
    /// The place focus mode was opened at, kept until the words have loaded.
    @ObservationIgnored private var startOffset = 0
    /// The book's language, which decides how it is split into words and timed.
    @ObservationIgnored private var language: String?
    /// For Japanese, how many characters come before each word, and at the end, how many
    /// there are in all: the time left is counted in characters.
    @ObservationIgnored private var charactersBefore: [Int] = []

    /// True for a Japanese book, where speed is counted in characters.
    private(set) var isJapanese = false
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

    /// - Parameter sleep: Waits between flashes. Tests pass one that returns at once.
    init(
        wordsPerMinute: Int = 300,
        phraseLength: Int = 1,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.wordsPerMinute = min(max(wordsPerMinute, Self.speeds.lowerBound), Self.speeds.upperBound)
        self.phraseLength = min(max(phraseLength, Self.phraseLengths.lowerBound), Self.phraseLengths.upperBound)
        self.sleep = sleep
    }

    /// Loads a book's text and starts at the word nearest a text offset.
    /// - Parameter language: The book's language as a BCP 47 code, when known.
    func load(text: String, at offset: Int, language: String? = nil) async {
        startOffset = offset
        self.language = language
        isJapanese = JapaneseText.isJapanese(code: language)
        let japanese = isJapanese
        let (words, counts) = await Task.detached(priority: .userInitiated) {
            let words = FocusText.words(in: text, language: language)
            var counts: [Int] = []
            if japanese {
                counts.reserveCapacity(words.count + 1)
                var total = 0
                for word in words {
                    counts.append(total)
                    total += FocusText.readingLength(of: word.text)
                }
                counts.append(total)
            }
            return (words, counts)
        }.value
        self.words = words
        charactersBefore = counts
        hasFinished = false
        index = FocusText.wordIndex(at: offset, in: words)
    }

    /// The words on screen now.
    var phrase: [FocusWord] {
        Array(words[min(index, words.count)..<min(index + phraseLength, words.count)])
    }

    /// Where the reader is in the text: the start of the phrase on screen. Before the
    /// words have loaded it is the place focus mode was opened at.
    var offset: Int {
        words.indices.contains(index) ? words[index].range.lowerBound : startOffset
    }

    var progress: Double {
        words.isEmpty ? 0 : Double(index) / Double(words.count)
    }

    var isAtEnd: Bool {
        index + phraseLength >= words.count
    }

    /// Minutes left at the current speed.
    var minutesLeft: Int {
        if isJapanese, let total = charactersBefore.last, charactersBefore.indices.contains(index) {
            return Int((Double(total - charactersBefore[index]) / Double(charactersPerMinute)).rounded(.up))
        }
        return Int((Double(max(words.count - index, 0)) / Double(wordsPerMinute)).rounded(.up))
    }

    /// The speed as Japanese counts it: characters a minute.
    var charactersPerMinute: Int {
        wordsPerMinute * FocusText.japaneseCharactersPerWord
    }

    func play() {
        guard !isPlaying, !words.isEmpty else { return }
        // Start over only after playing to the end. Opening or pausing on the last phrase
        // plays that phrase.
        if hasFinished { index = 0 }
        hasFinished = false
        isPlaying = true
        player = Task { [weak self] in
            while let self, !Task.isCancelled, self.isPlaying {
                await self.sleep(FocusText.duration(for: self.phrase, wordsPerMinute: self.wordsPerMinute, language: self.language))
                guard !Task.isCancelled, self.isPlaying else { return }
                if self.isAtEnd {
                    self.isPlaying = false
                    self.hasFinished = true
                    return
                }
                self.index += self.phraseLength
            }
        }
    }

    func pause() {
        isPlaying = false
        player?.cancel()
        player = nil
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    /// Steps back or forward by phrases, for rereading. Pauses first.
    func step(by phrases: Int) {
        pause()
        hasFinished = false
        index = min(max(index + phrases * phraseLength, 0), max(words.count - 1, 0))
    }

    /// Jumps back to the start of the current sentence, or the one before if already there.
    func backToSentenceStart() {
        pause()
        hasFinished = false
        var candidate = index
        if candidate > 0, Self.endsSentence(words[candidate - 1].text) {
            candidate -= 1
        }
        while candidate > 0, !Self.endsSentence(words[candidate - 1].text) {
            candidate -= 1
        }
        index = candidate
    }

    func changeSpeed(by steps: Int) {
        setSpeed(wordsPerMinute + steps * Self.speedStep)
    }

    /// Sets the speed, kept within the range focus mode supports.
    func setSpeed(_ wordsPerMinute: Int) {
        self.wordsPerMinute = min(max(wordsPerMinute, Self.speeds.lowerBound), Self.speeds.upperBound)
    }

    /// Sets how many words flash together, from one to four.
    func setPhraseLength(_ length: Int) {
        phraseLength = min(max(length, Self.phraseLengths.lowerBound), Self.phraseLengths.upperBound)
    }

    private static func endsSentence(_ word: String) -> Bool {
        FocusText.endsSentence(word)
    }
}
