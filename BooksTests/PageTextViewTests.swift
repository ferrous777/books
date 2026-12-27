import Foundation
import SwiftUI
import SwiftUIKit
import Testing
import UIKit
@testable import Books

/// The page view lays the spoken word's letters over the page's own, so the two have to
/// be set alike in every kind of book.
@MainActor
struct PageTextViewTests {
    static let size = CGSize(width: 340, height: 480)

    static let english = PageTextUIView.Content(
        text: "The quick brown fox jumps over the lazy dog, again and again, until the page has more than two lines.",
        style: PageStyle(fontSize: 18), color: .black, highlightColor: .red)

    static func japanese(vertical: Bool) -> PageTextUIView.Content {
        PageTextUIView.Content(
            text: "吾輩は猫である。名前はまだ無い。どこで生れたかとんと見当がつかぬ。何でも薄暗いじめじめした所でニャーニャー泣いていた事だけは記憶している。",
            ruby: [RubySpan(location: 0, length: 2, reading: "わがはい"), RubySpan(location: 3, length: 1, reading: "ねこ")],
            style: PageStyle(fontSize: 18, script: PageStyle.script(forLanguage: "ja"), isVertical: vertical, showsFurigana: true),
            color: .black, highlightColor: .red)
    }

    static var contents: [PageTextUIView.Content] { [english, japanese(vertical: false), japanese(vertical: true)] }

    @Test func theSpokenWordsLettersSitOverThePagesOwn() {
        for content in Self.contents {
            let plain = TypesetPage(content, color: .black, size: Self.size)
            let inked = TypesetPage(content, color: .red, isInked: true, size: Self.size)
            for offset in 0..<content.text.utf16.count {
                #expect(plain.bands(for: offset..<(offset + 1)) == inked.bands(for: offset..<(offset + 1)))
            }
        }
    }

    @Test func bandsAreMeasuredFromTheTopLeft() throws {
        for content in Self.contents {
            let page = TypesetPage(content, color: .black, size: Self.size)
            let length = content.text.utf16.count
            let first = try #require(page.bands(for: 0..<1).first)
            let last = try #require(page.bands(for: (length - 1)..<length).first)
            if content.style.isVertical {
                #expect(first.midX > last.midX, "columns run from right to left")
            } else {
                #expect(first.midY < last.midY, "lines run down the page")
            }
            #expect(page.bands(for: (length - 1)..<(length + 1)).isEmpty, "a range past the text marks nothing")
        }
    }

    // MARK: - Following the voice

    /// A page on screen with one word marked, and the words of its first two lines.
    private func markedPage() throws -> (view: PageTextUIView, first: [Range<Int>], second: [Range<Int>]) {
        let view = PageTextUIView(frame: CGRect(origin: .zero, size: Self.size))
        view.layoutIfNeeded()
        let page = TypesetPage(Self.english, color: .black, size: Self.size)
        let words = FocusText.words(in: Self.english.text).map(\.range)
        let top = try #require(page.bands(for: words[0]).first).midY
        let first = words.filter { page.bands(for: $0).first?.midY == top }
        view.show(Self.english, marks: Self.spoken(first[0]))
        return (view, first, Array(words.dropFirst(first.count)))
    }

    private static func spoken(_ word: Range<Int>, passages: [Range<Int>] = []) -> PageTextUIView.Marks {
        PageTextUIView.Marks(passages: passages, sentence: 0..<english.text.utf16.count, word: word, hasSpokenWord: true)
    }

    private func layers(_ view: PageTextUIView) -> [CAShapeLayer] {
        [view.markerLayer, view.inkMask, view.underlineLayer]
    }

    @Test(.enabled(if: !UIAccessibility.isReduceMotionEnabled))
    func aGlideStopsWhenTheVoiceMovesToANewLine() throws {
        let (view, first, second) = try markedPage()
        view.show(Self.english, marks: Self.spoken(first[1]))
        #expect(layers(view).allSatisfy { $0.animation(forKey: "path") != nil }, "a step along a line glides")

        view.show(Self.english, marks: Self.spoken(second[0]))
        #expect(layers(view).allSatisfy { $0.animation(forKey: "path") == nil }, "no glide is left running")
        #expect(layers(view).allSatisfy { $0.animation(forKey: "opacity") != nil }, "the new line fades in")
    }

    @Test func thePageIsSetInTheHighlightColourOnlyWhileReadingAloud() throws {
        let view = PageTextUIView(frame: CGRect(origin: .zero, size: Self.size))
        view.layoutIfNeeded()
        view.show(Self.english, marks: .init(highlight: 0..<3))
        #expect(view.inkView.page == nil && view.inkView.isHidden)

        view.show(Self.english, marks: Self.spoken(4..<9))
        #expect(view.inkView.page != nil && !view.inkView.isHidden)
        view.show(Self.english, marks: .init(sentence: 0..<20))
        #expect(view.inkView.page != nil, "kept between words")

        view.show(Self.english, marks: .init())
        #expect(view.inkView.page == nil && view.inkView.isHidden, "let go when reading stops")
    }

    @Test func aNewLayoutPutsTheMarkInPlace() throws {
        let (view, first, _) = try markedPage()
        view.show(Self.english, marks: Self.spoken(first[1]))
        var larger = Self.english
        larger.style = PageStyle(fontSize: 24)
        view.show(larger, marks: Self.spoken(first[2]))
        #expect(layers(view).allSatisfy { ($0.animationKeys() ?? []).isEmpty })
    }

    @Test func highlightingAPassageLeavesTheSpokenWordAlone() throws {
        let (view, first, _) = try markedPage()
        view.show(Self.english, marks: Self.spoken(first[0], passages: [first[2]]))
        #expect(layers(view).allSatisfy { ($0.animationKeys() ?? []).isEmpty && $0.opacity == 1 })
    }

    @Test func bothHalvesOfASentenceAcrossTwoPagesAreTintedAlike() {
        let view = PageTextUIView(frame: CGRect(origin: .zero, size: Self.size))
        view.layoutIfNeeded()
        view.show(Self.english, marks: .init(sentence: 0..<20, word: 4..<9, hasSpokenWord: true))
        #expect(view.tintLayer.opacity == 0.07)
        view.show(Self.english, marks: .init(sentence: 0..<20, word: nil, hasSpokenWord: true))
        #expect(view.tintLayer.opacity == 0.07, "the word is on the facing page")
        view.show(Self.english, marks: .init(sentence: 0..<20, word: nil, hasSpokenWord: false))
        #expect(view.tintLayer.opacity == 0.16, "the voice reports no words")
    }

    /// The marker glides only while the page's content compares equal, so a theme colour has
    /// to convert to an equal `UIColor` each time the reader updates.
    @Test func themeColoursStayEqualBetweenUpdates() {
        func colors() -> [UIColor] {
            let colors = WashiTheme().colors
            return [colors.text.primary, colors.feedback.danger.onSurface, colors.feedback.warning.onSurface].map { UIColor($0) }
        }
        #expect(colors() == colors())
    }
}
