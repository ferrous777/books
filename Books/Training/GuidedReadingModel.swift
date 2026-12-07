import Foundation
import Observation

/// Drives the three guided exercises: a guide moves through a passage at a set speed,
/// one word or one group at a time, optionally hiding what it has passed.
@MainActor
@Observable
final class GuidedReadingModel {
    enum WordState: Equatable {
        /// Not reached yet.
        case ahead
        /// Under the guide now.
        case current
        /// Already passed and still visible.
        case passed
        /// Already passed and hidden, so it cannot be reread.
        case hidden
    }

    let exercise: Exercise
    let passage: Passage
    private(set) var wordsPerMinute: Int
    /// Index of the first word under the guide. Equal to the word count when finished.
    private(set) var index = 0
    private(set) var isRunning = false

    @ObservationIgnored private var runner: Task<Void, Never>?
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

    init(
        exercise: Exercise, passage: Passage, wordsPerMinute: Int,
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        self.exercise = exercise
        self.passage = passage
        self.wordsPerMinute = min(max(wordsPerMinute, FocusModel.speeds.lowerBound), FocusModel.speeds.upperBound)
        self.sleep = sleep
    }

    /// How many words the guide covers at once.
    var groupSize: Int {
        exercise == .chunking ? 3 : 1
    }

    var isFinished: Bool {
        index >= passage.wordCount
    }

    var progress: Double {
        passage.wordCount == 0 ? 0 : Double(min(index, passage.wordCount)) / Double(passage.wordCount)
    }

    func state(ofWord word: Int) -> WordState {
        if word >= index + groupSize || isFinished && word >= index { return .ahead }
        if word >= index { return .current }
        return exercise == .noRegression ? .hidden : .passed
    }

    func changeSpeed(by steps: Int) {
        wordsPerMinute = min(max(wordsPerMinute + steps * FocusModel.speedStep, FocusModel.speeds.lowerBound),
                             FocusModel.speeds.upperBound)
    }

    func start() {
        guard !isRunning, passage.wordCount > 0 else { return }
        if isFinished { index = 0 }
        isRunning = true
        runner = Task { [weak self] in
            while let self, !Task.isCancelled, self.isRunning, !self.isFinished {
                let group = Double(min(self.groupSize, self.passage.wordCount - self.index))
                await self.sleep(.seconds(60.0 / Double(self.wordsPerMinute) * group))
                guard !Task.isCancelled, self.isRunning else { return }
                self.index = min(self.index + self.groupSize, self.passage.wordCount)
            }
            // A cancelled runner has been replaced or paused; the state is no longer its own.
            if !Task.isCancelled {
                self?.isRunning = false
            }
        }
    }

    func pause() {
        isRunning = false
        runner?.cancel()
        runner = nil
    }

    /// The record to save once the guide reaches the end.
    func record(date: Date = .now) -> TrainingRecord? {
        guard isFinished else { return nil }
        return TrainingRecord(date: date, exercise: exercise, wordsPerMinute: wordsPerMinute)
    }
}

/// The timed reading: the reader goes at their own pace, then answers questions.
@MainActor
@Observable
final class TimedDrillModel {
    enum Stage: Equatable {
        case ready
        case reading
        case questions
        case done
    }

    let passage: Passage
    let questions: [ClozeQuestion]
    private(set) var stage: Stage = .ready
    private(set) var wordsPerMinute = 0
    private(set) var answers: [Int: String] = [:]

    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private let now: () -> Date

    init(passage: Passage, questions: [ClozeQuestion], now: @escaping () -> Date = Date.init) {
        self.passage = passage
        self.questions = questions
        self.now = now
    }

    func startReading() {
        guard stage == .ready else { return }
        startedAt = now()
        stage = .reading
    }

    func finishReading() {
        guard stage == .reading, let startedAt else { return }
        let minutes = max(now().timeIntervalSince(startedAt), 1) / 60
        wordsPerMinute = Int((Double(passage.wordCount) / minutes).rounded())
        // No point asking about a passage that was not read.
        stage = questions.isEmpty || !isBelievable ? .done : .questions
    }

    func answer(_ question: ClozeQuestion, with choice: String) {
        guard stage == .questions else { return }
        answers[question.id] = choice
        if answers.count == questions.count {
            stage = .done
        }
    }

    /// Share of questions answered correctly. One when there were no questions to ask.
    var score: Double {
        guard !questions.isEmpty else { return 1 }
        let right = questions.filter { answers[$0.id] == $0.answer }.count
        return Double(right) / Double(questions.count)
    }

    /// Above this, nobody read the passage: Finished was tapped early. Such a reading is
    /// not saved, because the guided exercises take their pace from the last timed reading.
    static let fastestBelievableSpeed = 1200

    var isBelievable: Bool {
        wordsPerMinute <= Self.fastestBelievableSpeed
    }

    func record(date: Date = .now) -> TrainingRecord? {
        guard stage == .done, isBelievable else { return nil }
        return TrainingRecord(date: date, exercise: .timedDrill, wordsPerMinute: wordsPerMinute, score: score)
    }
}

/// The span drill: two words flash either side of a fixed dot, further apart after each
/// success and closer after each miss.
@MainActor
@Observable
final class PeripheralDrillModel {
    struct Round: Equatable {
        let left: String
        let right: String
        /// Characters of gap between the dot and each word.
        var span: Int
        /// The screen narrowed while the words were showing, so they may not all have been
        /// visible; a right answer then doesn't count toward the widest span.
        var wasNarrowed = false
        /// Four pairs to pick from, one of them the pair shown.
        let choices: [String]
    }

    enum Stage: Equatable {
        case ready
        case flashing
        case choosing
        case done
    }

    static let roundCount = 8
    static let spans: ClosedRange<Int> = 2...24
    static let flash: Duration = .milliseconds(350)
    /// Points of gap between the dot and each word, for each unit of span.
    static let pointsPerSpan: CGFloat = 6
    /// The most letters a flashed word has.
    static let longestWord = 7

    /// The widest span at which two of the longest words and the dot still fit in `width`.
    static func widestSpan(fitting width: CGFloat, characterWidth: CGFloat) -> Int {
        let room = width - characterWidth * CGFloat(longestWord * 2 + 1)
        let span = Int((room / (pointsPerSpan * 2)).rounded(.down))
        return min(max(span, spans.lowerBound), spans.upperBound)
    }

    private(set) var stage: Stage = .ready
    private(set) var round: Round?
    private(set) var roundNumber = 0
    private(set) var correct = 0
    /// The widest gap caught so far.
    private(set) var bestSpan = 0

    @ObservationIgnored private var span = 4
    /// The widest span the screen has room for.
    @ObservationIgnored private var widestSpan = PeripheralDrillModel.spans.upperBound
    @ObservationIgnored private let vocabulary: [String]
    @ObservationIgnored private var generator: any RandomNumberGenerator
    @ObservationIgnored private let sleep: @Sendable (Duration) async -> Void

    init(
        passage: Passage,
        generator: any RandomNumberGenerator = SystemRandomNumberGenerator(),
        sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }
    ) {
        let words = Set(passage.words.map {
            $0.trimmingCharacters(in: .punctuationCharacters.union(.symbols)).lowercased()
        }.filter { (4...Self.longestWord).contains($0.count) }).sorted()
        vocabulary = words.count >= 8 ? words : ["river", "stone", "window", "garden", "letter", "morning", "silver", "winter"]
        self.generator = generator
        self.sleep = sleep
    }

    /// Keeps the gap to what fits on screen, so a recorded span is one that was fully visible.
    func limitSpan(to widest: Int) {
        widestSpan = min(max(widest, Self.spans.lowerBound), Self.spans.upperBound)
        span = min(span, widestSpan)
        if var shown = round, shown.span > widestSpan {
            shown.span = widestSpan
            shown.wasNarrowed = true
            round = shown
        }
    }

    /// Shows the next pair for a moment, then asks which pair it was.
    func flashNext() async {
        guard stage == .ready else { return }
        let picks = vocabulary.shuffled(using: &generator)
        let (left, right, otherLeft, otherRight) = (picks[0], picks[1], picks[2], picks[3])
        // Each word shown is also in a wrong pair, so catching one word is not enough.
        let choices = [
            "\(left) \(right)", "\(left) \(otherRight)", "\(otherLeft) \(right)", "\(otherLeft) \(otherRight)"
        ]
        round = Round(left: left, right: right, span: span, choices: choices.shuffled(using: &generator))
        roundNumber += 1
        stage = .flashing
        await sleep(Self.flash)
        stage = .choosing
    }

    func choose(_ choice: String) {
        guard stage == .choosing, let round else { return }
        if choice == "\(round.left) \(round.right)" {
            correct += 1
            if !round.wasNarrowed { bestSpan = max(bestSpan, round.span) }
            span = min(span + 3, widestSpan)
        } else {
            span = max(span - 2, Self.spans.lowerBound)
        }
        self.round = nil
        stage = roundNumber >= Self.roundCount ? .done : .ready
    }

    func record(date: Date = .now) -> TrainingRecord? {
        guard stage == .done else { return nil }
        return TrainingRecord(
            date: date, exercise: .peripheral,
            score: Double(correct) / Double(Self.roundCount), span: bestSpan)
    }
}
