import Foundation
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
}
