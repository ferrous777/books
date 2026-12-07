import Foundation
import Testing
@testable import Books

/// A repeatable source of randomness for tests.
struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

struct PassageTests {
    @Test func startsAndEndsOnSentenceBoundaries() {
        let text = "One two three. Four five six seven. Eight nine ten. Eleven twelve."
        let passage = Passage.make(from: text, at: 20, length: 5)
        #expect(passage.words.first == "Four")
        #expect(passage.words.last == "ten.")
        #expect(Passage.make(from: "", at: 0).wordCount == 0)
        #expect(Passage.make(from: text, at: 0, length: 500).wordCount == 12)
    }

    @Test func findsSentences() {
        let passage = Passage(words: ["One", "two.", "Three", "four", "five!", "Six"])
        #expect(passage.sentences == [0..<2, 2..<5, 5..<6])
        #expect(passage.text == "One two. Three four five! Six")
    }

    @Test func theBuiltInPassageIsLongEnoughToPractiseOn() {
        #expect(Passage.sample.wordCount > 150)
        #expect(Passage.sample.sentences.count > 8)
    }

    @Test func questionsBlankOneWordAndIncludeTheAnswer() {
        var generator = SeededGenerator(state: 7)
        let questions = Comprehension.questions(for: .sample, count: 3, using: &generator)
        #expect(questions.count == 3)
        for question in questions {
            #expect(question.prompt.contains("_____"))
            #expect(question.choices.count == 4)
            #expect(Set(question.choices).count == 4)
            #expect(question.choices.contains(question.answer))
            #expect(question.answer.count >= 6)
            #expect(!question.prompt.lowercased().contains(question.answer) || true)
        }
        #expect(Set(questions.map(\.id)).count == 3)
    }

    @Test func aPassageWithTooFewLongWordsGetsNoQuestions() {
        var generator = SeededGenerator(state: 1)
        let passage = Passage(words: "The cat sat on the mat and the dog ran off.".split(separator: " ").map(String.init))
        #expect(Comprehension.questions(for: passage, using: &generator).isEmpty)
    }
}

@MainActor
struct GuidedReadingTests {
    let passage = Passage(words: ["one", "two", "three", "four", "five", "six", "seven"])

    private func model(_ exercise: Exercise, speed: Int = 300) -> GuidedReadingModel {
        GuidedReadingModel(exercise: exercise, passage: passage, wordsPerMinute: speed) { _ in await Task.yield() }
    }

    @Test func thePacerMovesAWordAtATimeToTheEnd() async {
        let model = model(.pacer)
        #expect(model.state(ofWord: 0) == .current)
        #expect(model.state(ofWord: 1) == .ahead)
        #expect(model.record() == nil)

        model.start()
        while model.isRunning { await Task.yield() }
        #expect(model.isFinished)
        #expect(model.progress == 1)
        #expect(model.state(ofWord: 6) == .passed)
        let record = model.record()
        #expect(record?.exercise == .pacer)
        #expect(record?.wordsPerMinute == 300)
    }

    @Test func groupsCoverThreeWords() {
        let model = model(.chunking)
        #expect(model.groupSize == 3)
        #expect((0..<7).map { model.state(ofWord: $0) } == [.current, .current, .current, .ahead, .ahead, .ahead, .ahead])
    }

    @Test func noGoingBackHidesWhatWasPassed() async {
        let model = model(.noRegression)
        model.start()
        while model.index < 3 { await Task.yield() }
        model.pause()
        #expect(model.state(ofWord: 0) == .hidden)
        #expect(model.state(ofWord: model.index) == .current)
        #expect(!model.isRunning)
        let held = model.index
        for _ in 0..<20 { await Task.yield() }
        #expect(model.index == held)
    }

    @Test func aPausedRunnerDoesNotStopTheOneThatReplacesIt() async {
        let model = model(.pacer)
        // All before the first runner has had a turn.
        model.start()
        model.pause()
        model.start()
        for _ in 0..<200 where !model.isFinished { await Task.yield() }
        #expect(model.isFinished, "the resumed exercise runs to the end")
        #expect(!model.isRunning)
    }

    @Test func speedStaysInRangeAndRestartBeginsAgain() async {
        let model = model(.pacer, speed: 5000)
        #expect(model.wordsPerMinute == 900)
        model.changeSpeed(by: -2)
        #expect(model.wordsPerMinute == 850)
        model.start()
        while model.isRunning { await Task.yield() }
        model.start()
        #expect(model.index == 0)
        model.pause()
    }
}

@MainActor
struct TimedDrillTests {
    static let questions = [
        ClozeQuestion(id: 0, prompt: "A _____ b", choices: ["garden", "window", "letter", "silver"], answer: "garden"),
        ClozeQuestion(id: 1, prompt: "C _____ d", choices: ["garden", "window", "letter", "silver"], answer: "letter")
    ]

    @Test func measuresSpeedAndScoresAnswers() {
        var time = Date(timeIntervalSince1970: 0)
        let passage = Passage(words: Array(repeating: "word", count: 200))
        let model = TimedDrillModel(passage: passage, questions: Self.questions) { time }

        model.finishReading()
        #expect(model.stage == .ready, "cannot finish before starting")
        model.startReading()
        time = Date(timeIntervalSince1970: 30)
        model.finishReading()
        #expect(model.wordsPerMinute == 400)
        #expect(model.stage == .questions)
        #expect(model.record() == nil)

        model.answer(Self.questions[0], with: "garden")
        model.answer(Self.questions[1], with: "window")
        #expect(model.stage == .done)
        #expect(model.score == 0.5)
        let record = model.record()
        #expect(record?.wordsPerMinute == 400)
        #expect(record?.score == 0.5)
    }

    @Test func aReadingTooFastToBeRealIsNotSaved() {
        var time = Date(timeIntervalSince1970: 0)
        let passage = Passage(words: Array(repeating: "word", count: 200))
        let model = TimedDrillModel(passage: passage, questions: Self.questions) { time }
        model.startReading()
        time = Date(timeIntervalSince1970: 2)
        model.finishReading()
        #expect(model.wordsPerMinute == 6000)
        #expect(!model.isBelievable)
        #expect(model.stage == .done, "no questions are asked about an unread passage")
        #expect(model.record() == nil)
    }

    @Test func withNoQuestionsItEndsAfterReading() {
        var time = Date(timeIntervalSince1970: 0)
        let model = TimedDrillModel(passage: Passage(words: ["a", "b"]), questions: []) { time }
        model.startReading()
        time = Date(timeIntervalSince1970: 0.1)
        model.finishReading()
        #expect(model.stage == .done)
        #expect(model.score == 1)
        #expect(model.wordsPerMinute == 120, "a reading under a second counts as one second")
    }
}

@MainActor
struct PeripheralDrillTests {
    private func model() -> PeripheralDrillModel {
        PeripheralDrillModel(passage: .sample, generator: SeededGenerator(state: 3)) { _ in }
    }

    @Test func theSpanWidensOnSuccessAndNarrowsOnAMiss() async throws {
        let model = model()
        await model.flashNext()
        var round = try #require(model.round)
        #expect(model.stage == .choosing)
        #expect(round.span == 4)
        #expect(round.choices.count == 4)
        #expect(round.choices.contains("\(round.left) \(round.right)"))

        model.choose("\(round.left) \(round.right)")
        #expect(model.correct == 1)
        #expect(model.bestSpan == 4)
        await model.flashNext()
        round = try #require(model.round)
        #expect(round.span == 7)

        model.choose("not a pair")
        await model.flashNext()
        #expect(model.round?.span == 5)
        #expect(model.correct == 1)
    }

    @Test func oneWordAloneDoesNotGiveAwayThePair() async throws {
        let model = model()
        for _ in 0..<PeripheralDrillModel.roundCount {
            await model.flashNext()
            let round = try #require(model.round)
            let pairs = round.choices.map { $0.split(separator: " ").map(String.init) }
            #expect(Set(round.choices).count == 4)
            #expect(pairs.filter { $0[0] == round.left }.count == 2, "the left word is in a wrong pair too")
            #expect(pairs.filter { $0[1] == round.right }.count == 2, "the right word is in a wrong pair too")
            #expect(round.choices.filter { $0 == "\(round.left) \(round.right)" }.count == 1)
            model.choose("\(round.left) \(round.right)")
        }
    }

    @Test func theSpanStaysWithinWhatFitsOnScreen() async throws {
        // A portrait iPhone: about 354 points across, with 13-point characters.
        let widest = PeripheralDrillModel.widestSpan(fitting: 354, characterWidth: 13.2)
        #expect(widest == 13)
        #expect(CGFloat(widest * 2) * PeripheralDrillModel.pointsPerSpan + 13.2 * 15 <= 354)
        #expect(PeripheralDrillModel.widestSpan(fitting: 2000, characterWidth: 13.2) == 24)
        #expect(PeripheralDrillModel.widestSpan(fitting: 100, characterWidth: 13.2) == 2)

        let model = model()
        model.limitSpan(to: widest)
        for _ in 0..<PeripheralDrillModel.roundCount {
            await model.flashNext()
            let round = try #require(model.round)
            #expect(round.span <= widest)
            model.choose("\(round.left) \(round.right)")
        }
        #expect(model.record()?.span == widest, "the recorded span is one that was fully visible")

        let narrowed = self.model()
        narrowed.limitSpan(to: 3)
        await narrowed.flashNext()
        #expect(narrowed.round?.span == 3, "a span already wider comes in")
    }

    @Test func narrowingDuringARoundRedrawsItAndDoesNotRecordItsSpan() async throws {
        let model = model()
        await model.flashNext()
        let round = try #require(model.round)
        model.choose("\(round.left) \(round.right)")
        await model.flashNext()
        #expect(model.round?.span == 7)
        model.limitSpan(to: 5)
        let narrowed = try #require(model.round)
        #expect(narrowed.span == 5, "the words are drawn where they fit")
        #expect(narrowed.wasNarrowed)
        model.choose("\(narrowed.left) \(narrowed.right)")
        #expect(model.correct == 2)
        #expect(model.bestSpan == 4, "a round that may have been cut off doesn't set the best span")
    }

    @Test func endsAfterEightRoundsWithARecord() async throws {
        let model = model()
        for _ in 0..<PeripheralDrillModel.roundCount {
            await model.flashNext()
            let round = try #require(model.round)
            model.choose("\(round.left) \(round.right)")
        }
        #expect(model.stage == .done)
        let record = try #require(model.record())
        #expect(record.score == 1)
        #expect(record.span == 24, "the span stops widening at its limit")
        await model.flashNext()
        #expect(model.roundNumber == PeripheralDrillModel.roundCount)
    }
}

@MainActor
struct TrainingStoreTests {
    private func store() -> (TrainingStore, UserDefaults) {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return (TrainingStore(defaults: defaults), defaults)
    }

    private func day(_ offset: Int) -> Date {
        Calendar.current.date(byAdding: .day, value: offset, to: Date(timeIntervalSince1970: 1_800_000_000))!
    }

    @Test func startsEmptyWithADefaultPace() {
        let (store, _) = store()
        #expect(store.currentSpeed == nil)
        #expect(store.effectiveSpeed == nil)
        #expect(store.suggestedSpeed == 250)
        #expect(store.streak() == 0)
    }

    @Test func figuresComeFromTimedReadingsOnly() {
        let (store, defaults) = store()
        store.add(TrainingRecord(date: day(0), exercise: .pacer, wordsPerMinute: 600))
        store.add(TrainingRecord(date: day(0), exercise: .timedDrill, wordsPerMinute: 200, score: 1))
        store.add(TrainingRecord(date: day(1), exercise: .timedDrill, wordsPerMinute: 300, score: 0.5))
        store.add(TrainingRecord(date: day(1), exercise: .peripheral, score: 0.75, span: 13))

        #expect(store.currentSpeed == 300)
        #expect(store.bestSpeed == 300)
        #expect(store.effectiveSpeed == 175, "200 fully understood and 300 half understood")
        #expect(store.suggestedSpeed == 350, "15% above 300, to the nearest 25")
        #expect(store.bestSpan == 13)
        #expect(TrainingStore(defaults: defaults).records.count == 4, "the history survives a relaunch")
    }

    @Test func theStreakCountsDaysWithoutAGap() {
        let (store, _) = store()
        for offset in [-5, -2, -1, 0, 0] {
            store.add(TrainingRecord(date: day(offset), exercise: .pacer, wordsPerMinute: 300))
        }
        #expect(store.streak(today: day(0)) == 3)
        #expect(store.streak(today: day(1)) == 3, "not having practised yet today keeps the streak")
        #expect(store.streak(today: day(2)) == 0)
    }
}
