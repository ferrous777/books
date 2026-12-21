import Foundation
import Testing
@testable import Books

struct WordLookupTests {
    private func term(_ text: String, at offset: Int, japanese: Bool = false) -> String? {
        WordLookupText.target(at: offset, in: text, isJapanese: japanese)?.term
    }

    @Test func eitherSideOfADashLooksUpItsOwnWord() {
        let text = "wait—listen"
        #expect(term(text, at: 1) == "wait")
        #expect(term(text, at: 6) == "listen")
        #expect(WordLookupText.target(at: 6, in: text, isJapanese: false)?.range == 5..<11)
        #expect(term(text, at: 4) == "wait", "the dash belongs to the word before it")
    }

    @Test func aContractionStaysWhole() {
        #expect(term("I don’t know", at: 3) == "don’t")
        #expect(term("I don't know", at: 3) == "don't")
    }

    @Test func punctuationAfterAWordMeansThatWord() {
        let text = "Hello, world."
        #expect(term(text, at: 5) == "Hello")
        #expect(term(text, at: 12) == "world")
    }

    @Test func aDashOnItsOwnHasNothingToLookUp() {
        #expect(WordLookupText.target(at: 4, in: "one — two", isJapanese: false) == nil)
    }

    @Test func aSpaceLooksUpTheNextWordLikeATap() {
        #expect(term("one two", at: 3) == "two")
        #expect(term("one ", at: 3) == nil, "nothing after the last word")
    }

    @Test func japaneseUsesTheJapaneseWordBreaker() {
        #expect(term("猫が好きです。", at: 0, japanese: true) == "猫")
    }
}
