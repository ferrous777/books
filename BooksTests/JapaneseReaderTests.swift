import CoreText
import Foundation
import SpeechKit
import SpeechKitPlayback
import Testing
import UIKit
@testable import Books

private func substring(_ text: String, _ range: Range<Int>) -> String {
    (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
}

private func range(of part: String, in text: String) -> Range<Int> {
    let found = (text as NSString).range(of: part)
    return found.location..<(found.location + found.length)
}

/// Lets queued speech events reach their listeners.
@MainActor
private func settle() async {
    for _ in 0..<50 { await Task.yield() }
}

/// Words and sentences in Japanese, found with NaturalLanguage and the app's own rules.
@MainActor
struct JapaneseTextTests {
    static let opening = "吾輩は猫である。名前はまだ無い。"

    @Test func splitsJapaneseIntoWordsWithNaturalLanguage() {
        let string = Self.opening as NSString
        let words = JapaneseText.tokens(in: string, range: 0..<string.length).map { substring(Self.opening, $0) }
        #expect(words == ["吾輩", "は", "猫", "で", "ある", "名前", "は", "まだ", "無い"])
        #expect(JapaneseText.tokens(in: string, range: 3..<3).isEmpty)
        // Part of a text: ranges are places in the whole.
        let name = range(of: "名前", in: Self.opening)
        #expect(JapaneseText.tokens(in: string, range: name.lowerBound..<string.length).first == name)
    }

    @Test func focusWordsKeepTheirPunctuation() {
        let text = "「おい、待て。」と云った。\n\n　――そうか！　本当？"
        let words = FocusText.words(in: text, language: "ja")
        #expect(words.map(\.text) == ["「おい、", "待て。」", "と", "云っ", "た。", "――そう", "か！", "本当？"])
        // Every word is where it says it is, in order, and none overlap.
        var end = 0
        for word in words {
            #expect(substring(text, word.range) == word.text)
            #expect(word.range.lowerBound >= end)
            end = word.range.upperBound
        }
        #expect(FocusText.words(in: "", language: "ja").isEmpty)
        #expect(FocusText.words(in: "　\n\n", language: "ja").isEmpty)
        #expect(FocusText.words(in: "＊＊＊", language: "ja").map(\.text) == ["＊＊＊"], "a line of marks alone is shown as it is")
    }

    @Test func otherLanguagesAreSplitAtSpacesAsBefore() {
        let text = "It was the best of times."
        #expect(FocusText.words(in: text, language: "en") == FocusText.words(in: text))
        #expect(FocusText.words(in: text, language: nil) == FocusText.words(in: text))
        #expect(FocusText.words(in: text, language: "fr").map(\.text) == ["It", "was", "the", "best", "of", "times."])
        #expect(FocusText.wordRange(at: 4, in: text, language: "en") == 3..<6)
        #expect(FocusText.duration(for: FocusText.words(in: text), wordsPerMinute: 300, language: "en")
            == FocusText.duration(for: FocusText.words(in: text), wordsPerMinute: 300))
        #expect(!JapaneseText.isJapanese(code: "en") && !JapaneseText.isJapanese(code: nil) && !JapaneseText.isJapanese(code: "jv"))
        #expect(JapaneseText.isJapanese(code: "ja") && JapaneseText.isJapanese(code: "ja-JP"))
    }

    @Test func findsTheWordAtAPlace() {
        let text = Self.opening + "\n\n「おい。」"
        let cat = range(of: "猫", in: text)
        #expect(FocusText.wordRange(at: cat.lowerBound, in: text, language: "ja") == cat)
        let name = range(of: "名前", in: text)
        #expect(FocusText.wordRange(at: name.lowerBound + 1, in: text, language: "ja") == name, "inside a word")
        // On a full stop: the next word, as reading aloud and focus mode start from it.
        let stop = range(of: "。", in: text)
        #expect(FocusText.wordRange(at: stop.lowerBound, in: text, language: "ja") == name)
        // A tap on the full stop means the word it follows.
        let string = text as NSString
        #expect(JapaneseText.wordRange(at: stop.lowerBound, in: string, preferringPrevious: true) == range(of: "ある", in: text))
        // Across the paragraph break and the opening bracket to the next word.
        let last = range(of: "無い", in: text)
        let oi = range(of: "おい", in: text)
        #expect(JapaneseText.wordRange(at: last.upperBound, in: string) == oi)
        #expect(JapaneseText.wordRange(at: oi.lowerBound - 1, in: string, preferringPrevious: true) == oi, "an opening bracket belongs to what follows")
        #expect(JapaneseText.wordRange(at: oi.upperBound + 1, in: string, preferringPrevious: true) == oi, "a closing bracket to what it closes")
        #expect(JapaneseText.wordRange(at: oi.upperBound, in: string) == nil, "past the last word")
        #expect(JapaneseText.wordRange(at: string.length, in: string) == nil)
        #expect(JapaneseText.wordRange(at: -3, in: string) == range(of: "吾輩", in: text))
    }

    @Test func aSentenceEndsAtItsMarkAndTakesItsClosingBrackets() {
        func sentences(_ text: String) -> [String] {
            JapaneseText.sentences(in: text as NSString, range: 0..<text.utf16.count).map { substring(text, $0) }
        }
        #expect(sentences("吾輩は猫である。名前はまだ無い。") == ["吾輩は猫である。", "名前はまだ無い。"])
        #expect(sentences("本当か！　そうか？　うん。") == ["本当か！", "そうか？", "うん。"])
        #expect(sentences("何だ！？そうか。") == ["何だ！？", "そうか。"], "marks together end one sentence")
        // A quotation takes its closing bracket; the next quotation starts a new sentence.
        #expect(sentences("「そうか。」「うん。」") == ["「そうか。」", "「うん。」"])
        #expect(sentences("『行こう！』　彼は立った。") == ["『行こう！』", "彼は立った。"])
        // A quotation that ends inside a sentence does not end it.
        #expect(sentences("「おい。」と云った。次の文。") == ["「おい。」と云った。", "次の文。"])
        // Sentences inside a long quotation are sentences; what follows it goes with the last.
        #expect(sentences("「おい。待て。」と云った。") == ["「おい。", "待て。」と云った。"])
        #expect(sentences("（笑）そうだ。") == ["（笑）そうだ。"])
        #expect(sentences("円周率は3.14である。Mr. Smith が来た。") == ["円周率は3.14である。", "Mr.", "Smith が来た。"])
        #expect(sentences("終わりのない文") == ["終わりのない文"])
        #expect(sentences("　　") == ["　　"], "nothing to find comes back whole")

        let text = "一。\n\n　二だ。三だ！"
        #expect(ReadAloudModel.sentences(in: text, range: 4..<text.utf16.count, language: "ja").map { substring(text, $0) } == ["二だ。", "三だ！"])
        #expect(ReadAloudModel.sentences(in: "One. Two.", range: 0..<9, language: "en") == ReadAloudModel.sentences(in: "One. Two.", range: 0..<9))
    }

    @Test func sentencesOfARealWorkCoverItsTextWithoutBreakingQuotations() throws {
        let content = try Fixture.content(Fixture.restaurant)
        let text = content.text
        var count = 0
        for paragraph in ReadAloudModel.paragraphs(in: text) {
            let sentences = ReadAloudModel.sentences(in: text, range: paragraph, language: "ja")
            var end = paragraph.lowerBound
            for sentence in sentences {
                #expect(sentence.lowerBound >= end && sentence.upperBound <= paragraph.upperBound)
                let string = substring(text, sentence)
                #expect(!string.hasSuffix("「"), "an opening bracket goes with what it opens: \(string)")
                #expect(string.first.map { !"」』。、".contains($0) } ?? false, "no sentence starts with a closing mark: \(string)")
                end = sentence.upperBound
                count += 1
            }
        }
        #expect(count > 150)
        let first = ReadAloudModel.sentences(in: text, range: ReadAloudModel.paragraphs(in: text)[1], language: "ja")
        #expect(first.map { substring(text, $0) } == ["「ぜんたい、ここらの山は怪しからんね。", "鳥も獣も一疋も居やがらん。", "なんでも構わないから、早くタンタアーンと、やって見たいもんだなあ。」"])
    }

    @Test func focusTimingFollowsTheCharactersShown() {
        func seconds(_ words: [String], speed: Int = 300) -> Double {
            let duration = FocusText.duration(for: words.map { FocusWord(text: $0, range: 0..<$0.utf16.count) }, wordsPerMinute: speed, language: "ja")
            return Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        }
        // At 300 words a minute a word of English has 0.2 seconds; so have two characters.
        #expect(abs(seconds(["吾輩"]) - 0.2) < 0.001)
        #expect(abs(seconds(["ニャーニャー"]) - 0.6) < 0.001, "six characters, three times as long")
        #expect(abs(seconds(["は"]) - 0.12) < 0.001, "one kana still has long enough to be seen")
        #expect(seconds(["猫"]) < seconds(["吾輩"]) && seconds(["吾輩"]) < seconds(["見当"]) + 0.001)
        // Punctuation is not read, but gives a pause.
        #expect(abs(seconds(["「吾輩"]) - 0.2) < 0.001)
        #expect(abs(seconds(["ある。"]) - (0.2 + 0.24)) < 0.001)
        #expect(abs(seconds(["ある。」"]) - (0.2 + 0.24)) < 0.001, "a closing bracket after the full stop")
        #expect(abs(seconds(["おい、"]) - (0.2 + 0.1)) < 0.001)
        #expect(abs(seconds(["吾輩", "は"]) - 0.3) < 0.001, "a phrase is as long as its characters")
        #expect(abs(seconds(["吾輩"], speed: 600) - 0.1) < 0.001)
        #expect(FocusText.endsSentence("ある。") && FocusText.endsSentence("本当？」") && !FocusText.endsSentence("おい、"))
    }
}

@MainActor
struct JapaneseFocusTests {
    @Test func focusModeShowsJapaneseAWordAtATimeAndCountsInCharacters() async {
        let text = "吾輩は猫である。名前はまだ無い。\n\nどこで生れたかとんと見当がつかぬ。"
        let model = FocusModel(wordsPerMinute: 300, sleep: { _ in await Task.yield() })
        await model.load(text: text, at: range(of: "名前", in: text).lowerBound, language: "ja")
        #expect(model.isJapanese)
        #expect(model.words.map(\.text) == ["吾輩", "は", "猫", "で", "ある。", "名前", "は", "まだ", "無い。", "どこ", "で", "生れ", "た", "か", "と", "んと", "見当", "が", "つか", "ぬ。"])
        #expect(model.phrase.map(\.text) == ["名前"])
        #expect(model.offset == range(of: "名前", in: text).lowerBound)
        #expect(model.charactersPerMinute == 600)
        #expect(model.minutesLeft == 1)

        model.step(by: 2)
        #expect(model.phrase.map(\.text) == ["まだ"])
        model.backToSentenceStart()
        #expect(model.phrase.map(\.text) == ["名前"], "back to the start of its sentence")
        model.backToSentenceStart()
        #expect(model.phrase.map(\.text) == ["吾輩"], "and then of the one before")

        model.setPhraseLength(3)
        #expect(model.phrase.map(\.text) == ["吾輩", "は", "猫"])

        // An English book is as it was.
        let english = FocusModel()
        await english.load(text: "One two three.", at: 0, language: "en")
        #expect(!english.isJapanese)
        #expect(english.words.map(\.text) == ["One", "two", "three."])
    }
}

/// Reading a Japanese book aloud.
@MainActor
struct JapaneseReadAloudTests {
    static let text = "　吾輩は猫である。名前はまだ無い。\n\n「おい。」と云った。"

    let engine = SilentEngine()
    let model: ReadAloudModel

    init() {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let speaker = Speaker(
            preferences: VoicePreferences(defaults: defaults),
            catalog: VoiceCatalog(systemVoices: ReadAloudTests.NoVoices(), neuralVoices: []),
            systemEngine: engine, neuralEngine: engine, audioSession: UnmanagedAudioSession())
        model = ReadAloudModel(speaker: speaker, session: PlaybackSession(speaker: speaker, system: SilentPlaybackSystem()))
    }

    @Test func readsSentenceBySentenceInAJapaneseVoice() async {
        model.start(bookID: "aozora-1", text: Self.text, at: 0, language: "ja", title: "吾輩は猫である", author: "夏目漱石")
        await settle()
        #expect(engine.spoken.first?.text == "吾輩は猫である。")
        #expect(engine.spoken.allSatisfy { $0.language == "ja" })
        #expect(model.sentenceRange == range(of: "吾輩は猫である。", in: Self.text))

        engine.finish()
        await settle()
        engine.finish()
        await settle()
        // The quotation and what follows it are one sentence, in the next paragraph.
        #expect(engine.spoken.map(\.text) == ["吾輩は猫である。", "名前はまだ無い。", "「おい。」と云った。"])
        #expect(model.sentenceRange == range(of: "「おい。」と云った。", in: Self.text))
        model.stop()
    }

    @Test func marksWholeWordsWhateverTheVoiceReports() async {
        model.start(bookID: "aozora-1", text: Self.text, at: 0, language: "ja", title: "T", author: "")
        await settle()
        // The voice reports 吾輩は as one stretch; the page marks the words it covers.
        engine.reachWord(0..<3)
        await settle()
        #expect(model.wordRange == range(of: "吾輩は", in: Self.text))
        // A report that starts or ends inside a word is widened to the whole word.
        engine.reachWord(4..<6)
        await settle()
        #expect(model.wordRange.map { substring(Self.text, $0) } == "である", "で and the first half of ある")
        #expect(ReadAloudModel.wholeWords(covering: 1..<2, in: Self.text as NSString) == range(of: "吾輩", in: Self.text))
        #expect(ReadAloudModel.wholeWords(covering: 8..<9, in: Self.text as NSString) == 8..<9, "on a full stop: left as reported")
        model.stop()
    }

    @Test func japaneseGoesToTheVoiceInShorterPieces() {
        #expect(ReadAloudModel.pieceLimit(for: "ja") == 120)
        #expect(ReadAloudModel.pieceLimit(for: "en") == ReadAloudModel.defaultPieceLimit)
        let long = String(repeating: "山の上から見ると、町は小さく見えて、", count: 12) + "川が光っていた。"
        let pieces = ReadAloudModel.pieces(in: long, range: 0..<long.utf16.count, limit: 120, language: "ja")
        #expect(pieces.count > 1)
        #expect(pieces.allSatisfy { $0.count <= 120 })
        #expect(pieces.dropLast().allSatisfy { substring(long, $0).hasSuffix("、") }, "split where a reader would pause")
        #expect(pieces.map { substring(long, $0) }.joined() == long)
    }
}

/// Pages of Japanese: an even grid of lines, furigana, and vertical writing.
struct JapaneseLayoutTests {
    let size = CGSize(width: 340, height: 620)
    let horizontal = PageStyle(fontSize: 18, script: .japanese)
    let vertical = PageStyle(fontSize: 18, script: .japanese, isVertical: true)

    private func pageText(_ content: BookContent, _ page: Range<Int>) -> (text: String, ruby: [RubySpan]) {
        let text = substring(content.text, page)
        let ruby = content.ruby.filter { $0.location >= page.lowerBound && $0.location + $0.length <= page.upperBound }
            .map { RubySpan(location: $0.location - page.lowerBound, length: $0.length, reading: $0.reading) }
        return (text, ruby)
    }

    @Test func japaneseBooksAreSetInTheirOwnWay() {
        #expect(PageStyle.script(forLanguage: "ja") == .japanese)
        #expect(PageStyle.script(forLanguage: "en") == .spaced)
        #expect(PageStyle.script(forLanguage: nil) == .spaced)
        #expect(PageStyle(fontSize: 18) == PageStyle(fontSize: 18, script: .spaced, isVertical: false, showsFurigana: true))
        #expect(horizontal.font.fontName == "HiraMinProN-W3")
        #expect(horizontal.linePitch == 34, "room for furigana between the lines")
        #expect(PageStyle(fontSize: 18, script: .japanese, showsFurigana: false).linePitch == 31)
    }

    @Test func pagesCoverARealBookAndEachPageHoldsWhatWasCountedOntoIt() throws {
        let content = try Fixture.content(Fixture.tenNights)
        let length = content.text.utf16.count
        for style in [horizontal, vertical, PageStyle(fontSize: 26, script: .japanese, isVertical: true, showsFurigana: false)] {
            let pages = Paginator.pages(in: content.text, ruby: content.ruby, style: style, size: size)
            #expect(pages.count > 10)
            #expect(pages.first?.lowerBound == 0)
            #expect(pages.last?.upperBound == length)
            let metrics = GridLayout.Metrics(style: style, size: size)
            for (index, page) in pages.enumerated() {
                if index > 0 {
                    // Only line breaks fall between pages.
                    let gap = substring(content.text, pages[index - 1].upperBound..<page.lowerBound)
                    let onlyBreaks = gap.allSatisfy { $0.isNewline }
                    #expect(onlyBreaks, "page \(index)")
                }
                // Set again on its own, as it is drawn, the page holds exactly its text.
                let (text, ruby) = pageText(content, page)
                let layout = GridLayout(text: text, ruby: ruby, style: style, size: size)
                #expect(layout.end == text.utf16.count, "page \(index) of \(pages.count) fits")
                #expect((layout.lines.map(\.slot).max() ?? 0) < metrics.slots)
                #expect(layout.lines.first?.slot == 0, "no gap at the top of a page")
                #expect(layout.lines.map(\.range.count).reduce(0, +) <= text.utf16.count)
            }
            // Full pages are full: all but the last use nearly every line.
            let used = pages.dropLast().map { page -> Int in
                let (text, ruby) = pageText(content, page)
                return (GridLayout(text: text, ruby: ruby, style: style, size: size).lines.map(\.slot).max() ?? 0) + 1
            }
            #expect(used.allSatisfy { $0 >= metrics.slots - 1 }, "\(used) of \(metrics.slots)")
        }
    }

    @Test func linesAreEvenlySpacedWhetherOrNotTheyCarryFurigana() throws {
        let text = "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。吾輩はここで始めて人間というものを見た。"
        // Furigana on the first line only.
        let ruby = [RubySpan(location: 0, length: 2, reading: "わがはい"), RubySpan(location: 3, length: 1, reading: "ねこ")]
        let layout = GridLayout(text: text, ruby: ruby, style: horizontal, size: size)
        try #require(layout.lines.count >= 4)
        let tops = layout.lines.map { layout.bands(for: $0.range)[0].minY }
        for index in 1..<tops.count {
            #expect(abs((tops[index] - tops[index - 1]) - horizontal.linePitch) < 0.01, "line \(index)")
        }
        // The same text without furigana breaks and sits the same.
        let plain = GridLayout(text: text, style: horizontal, size: size)
        #expect(plain.lines.map(\.range) == layout.lines.map(\.range))
        #expect(plain.lines.map { plain.bands(for: $0.range)[0].minY } == tops)
        // Room is left above the first line for its furigana.
        #expect(tops[0] >= horizontal.fontSize * 0.5)
        // With furigana turned off the lines sit closer.
        let closer = PageStyle(fontSize: 18, script: .japanese, showsFurigana: false)
        let tight = GridLayout(text: text, ruby: ruby, style: closer, size: size)
        #expect(abs(tight.bands(for: tight.lines[1].range)[0].minY - tight.bands(for: tight.lines[0].range)[0].minY - 31) < 0.01)
    }

    @Test func furiganaIsAttachedToItsCharactersAndCanBeTurnedOff() {
        let text = "吾輩は猫である。"
        let ruby = [RubySpan(location: 0, length: 2, reading: "わがはい"), RubySpan(location: 3, length: 1, reading: RubySpan.emphasisMark)]
        let key = NSAttributedString.Key(kCTRubyAnnotationAttributeName as String)
        func readings(_ style: PageStyle) -> [String] {
            let attributed = GridLayout.attributed(text, ruby: ruby, style: style)
            #expect(attributed.string == text, "the text itself carries no readings")
            var found: [String] = []
            attributed.enumerateAttribute(key, in: NSRange(location: 0, length: attributed.length)) { value, range, _ in
                guard let value else { return }
                let annotation = value as! CTRubyAnnotation
                let reading = CTRubyAnnotationGetTextForPosition(annotation, .before) as String? ?? ""
                found.append("\((text as NSString).substring(with: range))=\(reading)")
            }
            return found
        }
        #expect(readings(horizontal) == ["吾輩=わがはい", "猫=﹅"])
        #expect(readings(vertical) == ["吾輩=わがはい", "猫=﹅"])
        // Readings can be turned off; emphasis dots are part of the text and stay.
        #expect(readings(PageStyle(fontSize: 18, script: .japanese, showsFurigana: false)) == ["猫=﹅"])
        // A reading that would run past the text is ignored, not a crash.
        let outside = GridLayout.attributed(text, ruby: [RubySpan(location: 6, length: 9, reading: "x")], style: horizontal)
        #expect(outside.attribute(key, at: 6, effectiveRange: nil) == nil)
    }

    @Test func aReadingWiderThanItsCharactersTakesRoom() {
        let text = "所で泣いていた。"
        let plain = GridLayout(text: text, style: horizontal, size: size)
        let wide = GridLayout(text: text, ruby: [RubySpan(location: 0, length: 1, reading: "ところところところ")], style: horizontal, size: size)
        let after = range(of: "で", in: text)
        #expect(wide.bands(for: after)[0].minX > plain.bands(for: after)[0].minX + 10, "the next character is pushed along")
        // In vertical writing, down the column.
        let tall = GridLayout(text: text, ruby: [RubySpan(location: 0, length: 1, reading: "ところところところ")], style: vertical, size: size)
        let upright = GridLayout(text: text, style: vertical, size: size)
        #expect(tall.bands(for: after)[0].minY > upright.bands(for: after)[0].minY + 10)
    }

    @Test func findsTheCharacterUnderAPointOnAPageWithFurigana() throws {
        let content = try Fixture.content(Fixture.spiderThread)
        let pages = Paginator.pages(in: content.text, ruby: content.ruby, style: horizontal, size: size)
        let (text, ruby) = pageText(content, pages[0])
        let layout = GridLayout(text: text, ruby: ruby, style: horizontal, size: size)
        #expect(!ruby.isEmpty)
        let string = text as NSString
        var checked = 0
        for index in stride(from: 0, to: string.length, by: 7) where !JapaneseText.isSpace(string.character(at: index)) {
            let band = try #require(layout.bands(for: index..<(index + 1)).first, "character \(index)")
            #expect(band.width > 4 && abs(band.height - 18) < 0.01)
            #expect(layout.characterIndex(at: CGPoint(x: band.midX, y: band.midY)) == index, "character \(index) at \(band)")
            // The room above a line, where its furigana is, belongs to the line too.
            #expect(layout.characterIndex(at: CGPoint(x: band.midX, y: band.minY - 6)) == index)
            checked += 1
        }
        #expect(checked > 20)
        // Bands of a sentence over several lines: one for each line, top to bottom.
        let sentence = range(of: "御釈迦様は極楽の蓮池のふちを、独りでぶらぶら御歩きになっていらっしゃいました。", in: text)
        let bands = layout.bands(for: sentence)
        try #require(bands.count == 3, "\(bands)")
        #expect(bands[0].minY < bands[1].minY && bands[1].minY < bands[2].minY)
        #expect(bands[1].minX == 0 && bands[0].maxX > size.width - 20)
        // Margins and gaps find nothing.
        #expect(layout.characterIndex(at: CGPoint(x: -3, y: 40)) == nil)
        #expect(layout.characterIndex(at: CGPoint(x: 40, y: size.height + 5)) == nil)
        #expect(layout.characterIndex(at: CGPoint(x: 100, y: horizontal.linePitch * 1.5)) == nil, "the empty line under the heading")
        // Past the end of a paragraph's last line: its last character.
        let end = range(of: "なのでございましょう。", in: text)
        let lastBand = try #require(layout.bands(for: end).last)
        #expect(layout.characterIndex(at: CGPoint(x: size.width - 2, y: lastBand.midY)) == end.upperBound - 1)
    }

    @Test func verticalWritingRunsDownInColumnsFromTheRight() throws {
        let content = try Fixture.content(Fixture.spiderThread)
        let pages = Paginator.pages(in: content.text, ruby: content.ruby, style: vertical, size: size)
        let (text, ruby) = pageText(content, pages[0])
        let layout = GridLayout(text: text, ruby: ruby, style: vertical, size: size)
        let metrics = GridLayout.Metrics(style: vertical, size: size)
        #expect(metrics.slots == 10 && metrics.length == size.height)

        // Columns: the first is at the right edge, each next one a pitch to the left.
        let columns = layout.lines.map { layout.bands(for: $0.range)[0] }
        try #require(columns.count >= 8)
        #expect(columns[0].maxX <= size.width && columns[0].maxX > size.width - vertical.linePitch)
        #expect(size.width - columns[0].maxX >= vertical.fontSize * 0.5, "room at the right of the column for its furigana")
        for index in 1..<columns.count {
            let step = columns[index - 1].minX - columns[index].minX
            #expect(step > 0 && abs(step.truncatingRemainder(dividingBy: vertical.linePitch)) < 0.01, "column \(index) steps left by whole pitches")
            #expect(abs(columns[index].width - 18) < 0.01)
        }
        #expect(columns.allSatisfy { $0.minX >= 0 && $0.maxY <= size.height + 0.5 }, "nothing runs off the page")
        // Within a column characters go down the page.
        let body = try #require(layout.lines.first { $0.range.count > 20 })
        // (Past the space a paragraph opens with.)
        let first = try #require(layout.bands(for: (body.range.lowerBound + 1)..<(body.range.lowerBound + 2)).first)
        let fifth = try #require(layout.bands(for: (body.range.lowerBound + 5)..<(body.range.lowerBound + 6)).first)
        #expect(first.minY < fifth.minY && abs(first.minX - fifth.minX) < 0.01)
        #expect(abs(first.height - 18) < 0.5, "a character is a square")

        // A point finds its character, column by column.
        let string = text as NSString
        var checked = 0
        for index in stride(from: 0, to: string.length, by: 5) where !JapaneseText.isSpace(string.character(at: index)) {
            let band = try #require(layout.bands(for: index..<(index + 1)).first)
            #expect(layout.characterIndex(at: CGPoint(x: band.midX, y: band.midY)) == index, "character \(index) at \(band)")
            // The furigana beside a column, to its right, belongs to the column.
            #expect(layout.characterIndex(at: CGPoint(x: band.maxX + 5, y: band.midY)) == index)
            checked += 1
        }
        #expect(checked > 20)
        // A sentence over several columns: one band for each, right to left.
        let sentence = range(of: "御釈迦様は極楽の蓮池のふちを、独りでぶらぶら御歩きになっていらっしゃいました。", in: text)
        let bands = layout.bands(for: sentence)
        try #require(bands.count == 2, "\(bands)")
        #expect(bands[0].minX > bands[1].minX && bands[0].maxY > size.height - 30 && bands[1].minY == 0)
        // Below a short last column: its last character.
        let end = range(of: "なのでございましょう。", in: text)
        let lastBand = try #require(layout.bands(for: end).last)
        #expect(layout.characterIndex(at: CGPoint(x: lastBand.midX, y: size.height - 2)) == end.upperBound - 1)
        #expect(layout.characterIndex(at: CGPoint(x: size.width + 2, y: 20)) == nil)
    }

    @Test func paragraphsAreSetWithoutAGapAndASceneBreakWithOne() {
        let text = "　一行目。\n\n　二行目。\n\n\n\n　三行目。"
        for style in [horizontal, vertical] {
            let layout = GridLayout(text: text, style: style, size: size)
            #expect(layout.lines.map(\.slot) == [0, 1, 3], "the paragraph break takes no line; the empty line takes one")
            #expect(layout.lines.map { substring(text, $0.range).trimmingCharacters(in: .newlines) } == ["　一行目。", "　二行目。", "　三行目。"])
            #expect(layout.end == text.utf16.count)
        }
        // A page never starts with the gap.
        let pages = Paginator.pages(in: text, style: horizontal, size: CGSize(width: 340, height: 70))
        #expect(pages.map { substring(text, $0).trimmingCharacters(in: .newlines) } == ["　一行目。\n\n　二行目。", "　三行目。"])
        #expect(Paginator.pages(in: "", style: horizontal, size: size).isEmpty)
        #expect(Paginator.pages(in: "\n\n", style: vertical, size: size).isEmpty)
    }

    @Test func aPageDrawsWithFuriganaAcrossAndDown() throws {
        // Drawn into a bitmap, as the page view draws: the furigana puts ink in the room
        // beside the first line that a page without it leaves empty.
        let text = "吾輩は猫である。"
        let ruby = [RubySpan(location: 0, length: 2, reading: "わがはい")]
        func ink(_ style: PageStyle, ruby: [RubySpan], in region: (GridLayout) -> CGRect) -> Int {
            let layout = GridLayout(text: text, ruby: ruby, style: style, size: size, color: .black)
            let renderer = UIGraphicsImageRenderer(size: size, format: { let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true; return format }())
            let image = renderer.image { context in
                UIColor.white.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                context.cgContext.translateBy(x: 0, y: size.height)
                context.cgContext.scaleBy(x: 1, y: -1)
                layout.draw(in: context.cgContext)
            }
            return Self.darkPixels(in: image, region: region(layout).integral)
        }
        // Across: above the first two characters.
        let above: (GridLayout) -> CGRect = { layout in
            let band = layout.bands(for: 0..<2)[0]
            return CGRect(x: band.minX, y: band.minY - 11, width: band.width, height: 10)
        }
        #expect(ink(horizontal, ruby: ruby, in: above) > 20)
        #expect(ink(horizontal, ruby: [], in: above) == 0)
        // Down: to the right of them.
        let beside: (GridLayout) -> CGRect = { layout in
            let band = layout.bands(for: 0..<2)[0]
            return CGRect(x: band.maxX + 1, y: band.minY, width: 10, height: band.height)
        }
        #expect(ink(vertical, ruby: ruby, in: beside) > 20)
        #expect(ink(vertical, ruby: [], in: beside) == 0)
        // And the characters themselves are where their bands say.
        let characters: (GridLayout) -> CGRect = { $0.bands(for: 0..<8)[0] }
        #expect(ink(horizontal, ruby: [], in: characters) > 300)
        #expect(ink(vertical, ruby: [], in: characters) > 300)
    }

    static func darkPixels(in image: UIImage, region: CGRect) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
        let width = cgImage.width, height = cgImage.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return 0 }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        var count = 0
        // The bitmap's rows run from the top, as the page's points do.
        for y in max(Int(region.minY), 0)..<min(Int(region.maxY), height) {
            for x in max(Int(region.minX), 0)..<min(Int(region.maxX), width) where pixels[y * width + x] < 128 {
                count += 1
            }
        }
        return count
    }
}

/// The reader with a Japanese book open.
@MainActor
struct JapaneseReaderTests {
    let size = CGSize(width: 340, height: 620)

    private func reader(language: String? = "ja") async throws -> (model: ReaderModel, content: BookContent, library: LibraryStore) {
        let content = try Fixture.content(Fixture.spiderThread)
        var catalog = StubCatalog()
        catalog.text = content.text
        catalog.ruby = content.ruby
        let source = language == nil ? TextSource.internetArchive("kumo") : TextSource.aozora("cards/000879/files/92_ruby_164.zip")
        let entry = CatalogEntry(id: "aozora-000092", title: "蜘蛛の糸", author: "芥川竜之介", year: 1918, coverID: nil, sources: [source])
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        let library = LibraryStore(catalog: catalog, sync: LocalKeyValueSync(), defaults: defaults,
                                   directory: URL.temporaryDirectory.appending(path: name))
        try await library.add(entry)
        return (ReaderModel(bookID: entry.id, library: library), content, library)
    }

    @Test func opensAJapaneseBookWithItsFurigana() async throws {
        let (model, content, _) = try await reader()
        let style = PageStyle(fontSize: 18, script: .japanese)
        model.setLayout(style: style, pageSize: size, pagesPerSpread: 1)
        #expect(model.language == nil)
        await model.load()
        #expect(model.state == .ready)
        #expect(model.language == "ja")
        #expect(model.isJapanese)
        #expect(model.ruby == content.ruby)
        #expect(model.pages == Paginator.pages(in: content.text, ruby: content.ruby, style: style, size: size))
        #expect(model.pages.count >= 5)

        // Each page is given its own furigana, placed in the page's text.
        var total = 0
        for index in model.pages.indices {
            let text = model.text(onPage: index)
            for span in model.ruby(onPage: index) {
                let base = substring(text, span.range)
                let whole = content.ruby[total]
                #expect(span.reading == whole.reading && base == substring(content.text, whole.range), "page \(index): \(base)")
                total += 1
            }
        }
        #expect(total == content.ruby.count, "no reading is lost between pages")
        #expect(model.ruby(onPage: 999).isEmpty)
    }

    @Test func aBookWithNoLanguageGivenIsRecognisedFromItsText() async throws {
        let (model, _, library) = try await reader(language: nil)
        #expect(library.book(id: "aozora-000092")?.language == nil)
        await model.load()
        #expect(model.language == "ja")
        #expect(model.isJapanese)
    }

    @Test func tappingFindsAWordAcrossAndDown() async throws {
        for isVertical in [false, true] {
            let (model, content, library) = try await reader()
            let style = PageStyle(fontSize: 18, script: .japanese, isVertical: isVertical)
            model.setLayout(style: style, pageSize: size, pagesPerSpread: 1)
            await model.load()
            model.turn(by: 1)
            let page = model.pages[1]
            let layout = GridLayout(text: model.text(onPage: 1), ruby: model.ruby(onPage: 1), style: style, size: size)

            // Every word on the page is found by a tap in its middle. Words are those of the
            // book's paragraphs, as focus mode splits them; one cut by the page's edge is
            // left out here.
            let string = content.text as NSString
            let words = JapaneseText.lines(in: string).flatMap { JapaneseText.tokens(in: string, range: $0) }
                .filter { $0.lowerBound >= page.lowerBound && $0.upperBound <= page.upperBound }
            try #require(words.count > 50)
            for word in words {
                let onPage = (word.lowerBound - page.lowerBound)..<(word.upperBound - page.lowerBound)
                let band = try #require(layout.bands(for: onPage).first)
                let found = model.word(at: CGPoint(x: band.midX, y: band.midY), onPage: 1)
                #expect(found == word, "\(substring(content.text, word)) at \(band), vertical \(isVertical)")
            }
            // A tap on a full stop finds the word before it.
            let stop = try #require((page.lowerBound..<page.upperBound).first { substring(content.text, $0..<($0 + 1)) == "。" })
            let band = try #require(layout.bands(for: (stop - page.lowerBound)..<(stop - page.lowerBound + 1)).first)
            let before = try #require(model.word(at: CGPoint(x: band.midX, y: band.midY), onPage: 1))
            #expect(before.upperBound == stop)
            #expect(model.word(at: CGPoint(x: -4, y: 10), onPage: 1) == nil)

            // The cursor goes on the word, and reading starts there.
            let target = words[20]
            #expect(model.moveCursor(to: target.lowerBound) == target)
            #expect(model.cursor == target)
            #expect(model.spread == 1)
            #expect(model.startOffset == target.lowerBound)
            #expect(library.book(id: model.bookID)?.position == target.lowerBound)
            #expect(model.range(model.cursor, onPage: 1) == (target.lowerBound - page.lowerBound)..<(target.upperBound - page.lowerBound))
        }
    }

    @Test func turningFuriganaOffOrWritingDownThePageKeepsThePlace() async throws {
        let (model, content, library) = try await reader()
        model.setLayout(style: PageStyle(fontSize: 18, script: .japanese), pageSize: size, pagesPerSpread: 1)
        await model.load()
        let place = range(of: "こちらは地獄の底の血の池で", in: content.text).lowerBound
        model.show(offset: place)
        let across = model.pages.count

        for style in [
            PageStyle(fontSize: 18, script: .japanese, isVertical: true),
            PageStyle(fontSize: 18, script: .japanese, isVertical: true, showsFurigana: false),
            PageStyle(fontSize: 18, script: .japanese, showsFurigana: false)
        ] {
            model.setLayout(style: style, pageSize: size, pagesPerSpread: 1)
            while model.pages != Paginator.pages(in: content.text, ruby: content.ruby, style: style, size: size) {
                await Task.yield()
            }
            let showing = model.pages[model.pageIndexes(inSpread: model.spread)[0]]
            #expect(showing.contains(library.book(id: model.bookID)?.position ?? -1))
            #expect(showing.contains(place), "\(style)")
        }
        #expect(model.pages.count < across, "closer lines without furigana: fewer pages")
    }
}
