import Foundation
import Testing
@testable import Books

struct FocusTextTests {
    @Test func splitsWordsAndKeepsTheirPlaces() {
        let text = "It is a truth,\n\nuniversally  acknowledged."
        let words = FocusText.words(in: text)
        #expect(words.map(\.text) == ["It", "is", "a", "truth,", "universally", "acknowledged."])
        for word in words {
            let range = NSRange(location: word.range.lowerBound, length: word.range.count)
            #expect((text as NSString).substring(with: range) == word.text)
        }
        #expect(FocusText.words(in: "").isEmpty)
        #expect(FocusText.words(in: " \n ").isEmpty)
        #expect(FocusText.words(in: "end").map(\.range) == [0..<3])
    }

    @Test func findsTheWordAtAnOffset() {
        let words = FocusText.words(in: "one two three")
        #expect(FocusText.wordIndex(at: 0, in: words) == 0)
        #expect(FocusText.wordIndex(at: 2, in: words) == 0)
        #expect(FocusText.wordIndex(at: 3, in: words) == 1, "a gap belongs to the next word")
        #expect(FocusText.wordIndex(at: 8, in: words) == 2)
        #expect(FocusText.wordIndex(at: 999, in: words) == 2)
        #expect(FocusText.wordIndex(at: 5, in: []) == 0)
    }

    @Test func theFocusLetterSitsLeftOfCentre() {
        #expect(FocusText.focusLetterIndex(in: "a") == 0)
        #expect(FocusText.focusLetterIndex(in: "it") == 1)
        #expect(FocusText.focusLetterIndex(in: "truth") == 1)
        #expect(FocusText.focusLetterIndex(in: "single") == 2)
        #expect(FocusText.focusLetterIndex(in: "universally") == 3)
        #expect(FocusText.focusLetterIndex(in: "neighbourhoods,") == 4)
        #expect(FocusText.focusLetterIndex(in: "“Why") == 2, "an opening quote does not count as a letter")
        #expect(FocusText.focusLetterIndex(in: "—") == 0)
    }

    @Test func flashesLastLongerAtPunctuationAndForLongWords() {
        func seconds(_ words: [String], speed: Int = 300) -> Double {
            let duration = FocusText.duration(for: words.map { FocusWord(text: $0, range: 0..<1) }, wordsPerMinute: speed)
            return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
        #expect(abs(seconds(["truth"]) - 0.2) < 0.0001)
        #expect(abs(seconds(["truth"], speed: 600) - 0.1) < 0.0001)
        #expect(seconds(["truth,"]) > seconds(["truth"]))
        #expect(seconds(["truth."]) > seconds(["truth,"]))
        #expect(seconds(["truth.”"]) == seconds(["truth."]))
        #expect(seconds(["universally"]) > seconds(["truth"]))
        #expect(abs(seconds(["a", "single", "man"]) - 0.6) < 0.0001)
        // Punctuation counts wherever it falls in a phrase, not only on the last word.
        #expect(abs(seconds(["One", "two", "three.", "Four"]) - (0.8 + 0.2 * 1.2)) < 0.0001)
        #expect(abs(seconds(["Yes,", "he", "said.", "No"]) - (0.8 + 0.2 * 0.5 + 0.2 * 1.2)) < 0.0001)
    }
}

@MainActor
struct FocusModelTests {
    static let text = "One two three. Four five six seven. Eight nine."

    private func makeModel(speed: Int = 300, phrase: Int = 1, at offset: Int = 0) async -> FocusModel {
        let model = FocusModel(wordsPerMinute: speed, phraseLength: phrase) { _ in await Task.yield() }
        await model.load(text: Self.text, at: offset)
        return model
    }

    @Test func startsAtTheReadersPlace() async {
        let model = await makeModel(at: 15)
        #expect(model.phrase.map(\.text) == ["Four"])
        #expect(model.offset == 15)
        #expect(!model.isPlaying)
    }

    @Test func playsToTheEndAndStops() async {
        let model = await makeModel()
        model.play()
        #expect(model.isPlaying)
        while model.isPlaying { await Task.yield() }
        #expect(model.phrase.map(\.text) == ["nine."])
        #expect(model.isAtEnd)

        model.play()
        #expect(model.index == 0, "playing again at the end starts over")
        model.pause()
    }

    @Test func openedOnTheLastPhraseItPlaysFromThere() async {
        // "Eight" is within the last four words, so a four-word phrase reaches the end.
        let model = await makeModel(phrase: 4, at: 36)
        #expect(model.phrase.map(\.text) == ["Eight", "nine."])
        #expect(model.isAtEnd)
        model.play()
        #expect(model.phrase.map(\.text) == ["Eight", "nine."], "it does not jump to the beginning")
        while model.isPlaying { await Task.yield() }
        #expect(model.offset == 36)

        // Paused on the last phrase, it carries on from there too.
        let paused = await makeModel(at: 42)
        paused.play()
        paused.pause()
        paused.play()
        #expect(paused.phrase.map(\.text) == ["nine."])
        paused.pause()
    }

    @Test func beforeTheWordsLoadThePlaceIsWhereItOpened() async {
        let model = FocusModel()
        #expect(model.offset == 0)
        await model.load(text: "", at: 250)
        #expect(model.offset == 250, "closing early must not send the reader back to the start")
    }

    @Test func pauseHoldsThePlace() async {
        let model = await makeModel()
        model.play()
        model.pause()
        let index = model.index
        for _ in 0..<20 { await Task.yield() }
        #expect(model.index == index)
        #expect(!model.isPlaying)
    }

    @Test func phrasesShowSeveralWordsAndStepTogether() async {
        let model = await makeModel(phrase: 3)
        #expect(model.phrase.map(\.text) == ["One", "two", "three."])
        model.step(by: 1)
        #expect(model.phrase.map(\.text) == ["Four", "five", "six"])
        model.step(by: 5)
        #expect(model.phrase.map(\.text) == ["nine."], "the last phrase may be short")
        model.step(by: -99)
        #expect(model.index == 0)
    }

    @Test func goesBackToTheStartOfTheSentence() async {
        let model = await makeModel(at: 25)
        #expect(model.phrase.map(\.text) == ["six"])
        model.backToSentenceStart()
        #expect(model.phrase.map(\.text) == ["Four"])
        model.backToSentenceStart()
        #expect(model.phrase.map(\.text) == ["One"], "at a sentence start it goes to the one before")
        model.backToSentenceStart()
        #expect(model.index == 0)
    }

    @Test func speedAndPhraseLengthStayInRange() async {
        let model = await makeModel(speed: 5000, phrase: 9)
        #expect(model.wordsPerMinute == 900)
        #expect(model.phraseLength == 4)
        model.changeSpeed(by: 1)
        #expect(model.wordsPerMinute == 900)
        model.changeSpeed(by: -2)
        #expect(model.wordsPerMinute == 850)
        model.setSpeed(10)
        #expect(model.wordsPerMinute == 100)
        model.setPhraseLength(0)
        #expect(model.phraseLength == 1)
    }

    @Test func reportsProgressAndTimeLeft() async {
        let model = await makeModel(speed: 100)
        #expect(model.progress == 0)
        #expect(model.minutesLeft == 1)
        model.step(by: 3)
        #expect(abs(model.progress - 3.0 / 9.0) < 0.001)
        let empty = FocusModel()
        #expect(empty.progress == 0)
        #expect(empty.phrase.isEmpty)
        empty.play()
        #expect(!empty.isPlaying)
    }
}

@MainActor
struct ReaderPlaceTests {
    @Test func focusModeHandsItsPlaceBackToTheReader() async throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let library = LibraryStore(catalog: StubCatalog(), sync: LocalKeyValueSync(), defaults: defaults,
                                   directory: URL.temporaryDirectory.appending(path: name))
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 340, height: 620), pagesPerSpread: 1)
        await model.load()
        #expect(model.offset == 0)
        #expect(model.text == StubCatalog.sampleText)

        let target = model.pages[5].lowerBound + 40
        model.show(offset: target)
        #expect(model.spread == 5)
        #expect(library.book(id: entry.id)?.position == target, "the exact word is kept, not the page start")
        #expect(model.offset == model.pages[5].lowerBound)
        defaults.removePersistentDomain(forName: name)
    }
}

struct WordRangeTests {
    @Test func findsTheWordAtOrAfterAnOffset() {
        let text = "The quick  brown fox."
        #expect(FocusText.wordRange(at: 0, in: text) == 0..<3)
        #expect(FocusText.wordRange(at: 2, in: text) == 0..<3)
        #expect(FocusText.wordRange(at: 3, in: text) == 4..<9, "between words: the next one")
        #expect(FocusText.wordRange(at: 10, in: text) == 11..<16)
        #expect(FocusText.wordRange(at: 20, in: text) == 17..<21, "punctuation stays with its word")
        #expect(FocusText.wordRange(at: 21, in: text) == nil)
        #expect(FocusText.wordRange(at: -5, in: text) == 0..<3)
        #expect(FocusText.wordRange(at: 0, in: "  \n ") == nil)
        for word in FocusText.words(in: text) {
            #expect(FocusText.wordRange(at: word.range.lowerBound, in: text) == word.range)
        }
    }
}
