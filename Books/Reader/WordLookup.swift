import SwiftUI
import UIKit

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
