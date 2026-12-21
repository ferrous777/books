import NaturalLanguage
import SwiftUI
import UIKit

/// Finds the word to look up at a place in a book's text.
enum WordLookupText {
    /// A word to look up: its range in the text, where the cursor goes, and the term itself.
    struct Target: Equatable {
        let range: Range<Int>
        let term: String
    }

    /// The word at a text offset, as the dictionary knows words. Japanese words come from the
    /// same breaker as a tap. Elsewhere a tap marks everything between spaces, so the word is
    /// found within that by the system's word tokenizer: pressing "listen" in "wait—listen"
    /// looks up "listen", and "don't" stays whole. Punctuation straight after a word means
    /// that word. `nil` for a press on punctuation alone.
    static func target(at offset: Int, in text: String, isJapanese: Bool) -> Target? {
        let string = text as NSString
        let range = isJapanese
            ? JapaneseText.wordRange(at: offset, in: string, preferringPrevious: true)
            : dictionaryWord(at: offset, in: text)
        guard let range, let term = term(in: range, of: string) else { return nil }
        return Target(range: range, term: term)
    }

    /// The text of a range without the punctuation or spaces around it, clamped to the text.
    /// `nil` when nothing is left.
    static func term(in range: Range<Int>, of string: NSString) -> String? {
        let length = string.length
        let start = min(max(range.lowerBound, 0), length)
        let end = min(max(range.upperBound, start), length)
        let term = string.substring(with: NSRange(location: start, length: end - start))
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        return term.isEmpty ? nil : term
    }

    private static func dictionaryWord(at offset: Int, in text: String) -> Range<Int>? {
        // What a tap marks: the run between spaces, or the next one after a space.
        guard let chunk = FocusText.wordRange(at: offset, in: text), !chunk.isEmpty else { return nil }
        let offset = min(max(offset, chunk.lowerBound), chunk.upperBound - 1)
        let piece = (text as NSString).substring(with: NSRange(location: chunk.lowerBound, length: chunk.count))
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = piece
        let words = tokenizer.tokens(for: piece.startIndex..<piece.endIndex).map { token in
            let found = NSRange(token, in: piece)
            return (chunk.lowerBound + found.location)..<(chunk.lowerBound + found.location + found.length)
        }
        return words.first { $0.contains(offset) }
            ?? words.last { $0.upperBound <= offset }
            ?? words.first { $0.lowerBound > offset }
    }
}

/// A word the reader asked to look up, shown in the system dictionary.
struct LookedUpWord: Identifiable {
    let term: String
    var id: String { term }
}

/// The system dictionary's entry for a term: the same view as Look Up in other apps.
/// With no dictionary that has the term, it says so and offers to manage dictionaries.
struct DefinitionView: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}

/// A long press that reports where it landed, in the view's own coordinates, as soon as it
/// is recognised rather than when the finger lifts. SwiftUI's long press gives no location.
/// `onLift` runs once the finger leaves the screen, after any tap the same touch triggers.
struct LongPressAtLocation: UIGestureRecognizerRepresentable {
    var minimumDuration: TimeInterval = 0.5
    let onPress: @MainActor (CGPoint) -> Void
    var onLift: @MainActor () -> Void = {}

    func makeUIGestureRecognizer(context: Context) -> UILongPressGestureRecognizer {
        let recognizer = UILongPressGestureRecognizer()
        recognizer.minimumPressDuration = minimumDuration
        return recognizer
    }

    func handleUIGestureRecognizerAction(_ recognizer: UILongPressGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began:
            onPress(context.converter.localLocation)
        case .ended, .cancelled, .failed:
            // Afterwards, not now, so a tap ending with this touch still sees
            // that the press happened.
            Task { @MainActor in onLift() }
        default:
            break
        }
    }
}
