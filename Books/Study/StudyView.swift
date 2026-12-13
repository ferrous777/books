import AIKit
import AIKitLanguage
import SpeechKit
import SwiftUI
import SwiftUIKit

/// Study mode: one sentence at a time, read aloud and then explained, for as long as the
/// reader wants to stay on it.
struct StudyView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: StudyModel
    @State private var isRejecting = false
    @State private var rejectionNote = ""

    private let title: String
    private let text: String
    private let startOffset: Int
    /// Called with the reader's new place when study mode closes.
    private let onClose: (Int) -> Void

    init(
        bookID: String, title: String, text: String, startOffset: Int,
        readAloud: ReadAloudModel, lessons: LessonStore, onClose: @escaping (Int) -> Void
    ) {
        self.title = title
        self.text = text
        self.startOffset = startOffset
        self.onClose = onClose
        // Study mode speaks through the voice reading aloud uses, so a reading under way in
        // any window, of any book, stops first and saves its place.
        _model = State(initialValue: StudyModel(
            bookID: bookID, speaker: readAloud.speaker, store: lessons,
            stopOtherSpeech: { [readAloud] in readAloud.stop() }))
    }

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.colors.background.canvas)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { close() }
                    }
                }
        }
        .task { model.load(text: text, at: startOffset) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                // The reader may be back from turning Apple Intelligence on in Settings.
                model.retryIfUnavailable()
            } else {
                // No voice carries on with the app out of sight.
                model.stopSpeaking()
            }
        }
        .onChange(of: explanationIsShowing) { _, showing in
            if showing { AccessibilityNotification.Announcement("Explanation ready").post() }
        }
        .onDisappear { model.close() }
        .sheet(isPresented: $isRejecting) { rejectionSheet }
    }

    @ViewBuilder
    private var content: some View {
        if !model.isLoaded {
            ProgressView("Opening study mode")
        } else if !model.isLanguageSupported {
            ContentUnavailableView {
                Label("Study mode can't teach this book yet", systemImage: "character.book.closed")
            } description: {
                Text(model.languageCode.map {
                    "It explains English for now, and this book looks to be in \(StudyLanguage.name(code: $0))."
                } ?? "It explains English for now, and this book's language could not be told.")
            }
        } else {
            VStack(spacing: 0) {
                if model.isAtEnd {
                    ContentUnavailableView {
                        Label("The end of the book", systemImage: "book.closed")
                    } description: {
                        Text("There are no more sentences to study.")
                    }
                    .frame(maxHeight: .infinity)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: theme.spacing.stack.loose) {
                            StudySentenceView(text: model.sentenceText, spokenWord: model.spokenWord)
                            Divider()
                            explanation
                        }
                        .frame(maxWidth: 700, alignment: .leading)
                        .padding(theme.spacing.inset.spacious)
                        .frame(maxWidth: .infinity)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.hasHeard)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: model.explanation)
                    }
                    // Each sentence starts at the top, whatever was scrolled to on the last.
                    .id(model.sentence?.lowerBound)
                }
                Divider()
                controls
            }
        }
    }

    // MARK: - Explanation

    /// True while an explanation is on screen to be read.
    private var explanationIsShowing: Bool {
        if model.hasHeard, case .ready = model.explanation { return true }
        return false
    }

    @ViewBuilder
    private var explanation: some View {
        if !model.hasHeard {
            Label("The explanation follows the reading.", systemImage: "ear")
                .studyText(.body, secondary: true)
                .accessibilityIdentifier("study.listening")
        } else {
            switch model.explanation {
            case .loading:
                ProgressView("Writing the explanation")
                    .font(.body)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("study.loading")
            case .ready(let lesson):
                LessonView(lesson: lesson, language: model.language)
                rejection
            case .unavailable(let reason):
                problem(
                    title: StudyMessage.title(for: reason),
                    detail: StudyMessage.detail(for: reason) + " You can still listen to each sentence.",
                    symbol: "sparkles.slash")
            case .failed(let message):
                problem(title: "This sentence could not be explained", detail: message, symbol: "exclamationmark.triangle")
            case nil:
                EmptyView()
            }
        }
    }

    private func problem(title: String, detail: String, symbol: String) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.regular) {
            Label(title, systemImage: symbol).studyText(.body.weight(.semibold))
            Text(detail).studyText(.body, secondary: true)
            Button("Try again") { model.retry() }
                .buttonStyle(.kind(.secondary, size: .small, expandsHorizontally: false))
                .accessibilityIdentifier("study.retry")
        }
        .accessibilityIdentifier("study.problem")
    }

    /// The way to turn an explanation down. Whatever the model writes is shown; the reader
    /// decides whether it is good enough.
    private var rejection: some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
            Button("Write another explanation", systemImage: "arrow.triangle.2.circlepath") {
                rejectionNote = ""
                isRejecting = true
            }
            .buttonStyle(.kind(.outlined, size: .small, expandsHorizontally: false))
            .accessibilityHint("For when this one is wrong or does not help")
            .accessibilityIdentifier("study.reject")
            Text("Explanations are written on this device by Apple Intelligence and can be wrong.")
                .studyText(.subheadline, secondary: true)
        }
    }

    private var rejectionSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What was wrong with it?", text: $rejectionNote, axis: .vertical)
                        .lineLimit(3...6)
                        .accessibilityLabel("What was wrong with the explanation, if you want to say")
                } footer: {
                    Text("Saying is optional. Your note goes to Apple Intelligence with the sentence, and is kept on this device with the explanation it replaces.")
                }
            }
            .navigationTitle("Another explanation")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { isRejecting = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Write it") {
                        isRejecting = false
                        model.regenerate(note: rejectionNote)
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }

    // MARK: - Controls

    private var controls: some View {
        // Side by side where they fit; stacked at the largest text sizes.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.spacing.stack.regular) {
                backButton
                speechButton
                nextButton
            }
            VStack(spacing: theme.spacing.stack.regular) {
                nextButton
                HStack(spacing: theme.spacing.stack.regular) {
                    backButton
                    speechButton
                }
            }
        }
        .frame(maxWidth: 700)
        .padding(theme.spacing.inset.spacious)
        .frame(maxWidth: .infinity)
    }

    private var backButton: some View {
        Button("Back a sentence", systemImage: "backward.end") { model.previous() }
            .labelStyle(.iconOnly)
            .buttonStyle(.kind(.secondary, expandsHorizontally: false))
            .keyboardShortcut(.leftArrow, modifiers: [])
            .disabled(!model.canGoBack)
            .accessibilityIdentifier("study.back")
    }

    private var speechButton: some View {
        Button(model.isSpeaking ? "Stop reading" : "Read the sentence again",
               systemImage: model.isSpeaking ? "stop.fill" : "speaker.wave.2") {
            model.toggleSpeech()
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.kind(.secondary, expandsHorizontally: false))
        .keyboardShortcut(.space, modifiers: [])
        .disabled(model.isAtEnd)
        .accessibilityIdentifier("study.speech")
    }

    private var nextButton: some View {
        Button("Next sentence", systemImage: "forward.end") { model.next() }
            .buttonStyle(.kind(.primary))
            .keyboardShortcut(.rightArrow, modifiers: [])
            .disabled(model.isAtEnd)
            .accessibilityIdentifier("study.next")
    }

    private func close() {
        model.close()
        onClose(model.offset)
        dismiss()
    }
}

/// What to tell the reader when Apple Intelligence cannot write explanations: what has
/// happened, and what they can do about it.
enum StudyMessage {
    static func title(for reason: AIAvailability.Reason) -> String {
        switch reason {
        case .deviceNotEligible: "Explanations need Apple Intelligence"
        case .notEnabled: "Apple Intelligence is turned off"
        case .modelNotReady: "Apple Intelligence is getting ready"
        case .other: "Apple Intelligence isn't available right now"
        }
    }

    static func detail(for reason: AIAvailability.Reason) -> String {
        switch reason {
        case .deviceNotEligible:
            "Explanations are written by Apple Intelligence, which this device can't run."
        case .notEnabled:
            "Explanations are written by Apple Intelligence. Turn it on in Settings, under Apple Intelligence & Siri, then come back."
        case .modelNotReady:
            "Its model is still downloading. Keep the device on Wi-Fi and power, and try again in a few minutes."
        case .other:
            "Explanations are written by Apple Intelligence. Try again in a moment."
        }
    }
}

/// The sentence being studied, in the book's serif face, with the word being spoken marked.
struct StudySentenceView: View {
    @Environment(\.theme) private var theme
    let text: String
    var spokenWord: Range<Int>?

    var body: some View {
        Text(attributed)
            .font(.system(.title2, design: .serif))
            .foregroundStyle(theme.colors.text.primary)
            .lineSpacing(6)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityLabel(text)
            .accessibilityIdentifier("study.sentence")
    }

    private var attributed: AttributedString {
        var attributed = AttributedString(text)
        if let spokenWord,
           let range = Range(NSRange(location: spokenWord.lowerBound, length: spokenWord.count), in: text),
           let lower = AttributedString.Index(range.lowerBound, within: attributed),
           let upper = AttributedString.Index(range.upperBound, within: attributed) {
            attributed[lower..<upper].foregroundColor = theme.colors.feedback.danger.onSurface
        }
        return attributed
    }
}

/// One sentence's explanation: what it says, its hard words, and its grammar. Japanese
/// lessons also carry readings and characters, which show when a lesson has them.
struct LessonView: View {
    @Environment(\.theme) private var theme
    let lesson: SentenceLesson
    let language: TextLanguage

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.loose) {
            if !lesson.translation.isEmpty {
                section(language == .english ? "In plain English" : "Translation") {
                    Text(lesson.translation).studyText(.body)
                }
            }
            if !lesson.words.isEmpty {
                section("Words") {
                    ForEach(Array(lesson.words.enumerated()), id: \.offset) { _, word in
                        wordNote(word)
                    }
                }
            }
            if !lesson.characters.isEmpty {
                section("Characters") {
                    ForEach(Array(lesson.characters.enumerated()), id: \.offset) { _, character in
                        characterNote(character)
                    }
                }
            }
            if !lesson.grammar.isEmpty {
                section("Grammar") {
                    ForEach(Array(lesson.grammar.enumerated()), id: \.offset) { _, point in
                        VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                            Text(point.pattern).studyText(.body.weight(.semibold))
                            Text(point.explanation).studyText(.body)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if lesson.words.isEmpty, lesson.grammar.isEmpty, lesson.characters.isEmpty {
                Text("No hard words or constructions were picked out in this sentence.")
                    .studyText(.subheadline, secondary: true)
            }
        }
        .accessibilityIdentifier("study.lesson")
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.regular) {
            Text(title)
                .studyText(.subheadline.weight(.semibold), secondary: true)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func wordNote(_ word: WordNote) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
            Text(Self.heading(for: word))
                .font(.system(.body, design: .serif).weight(.semibold))
                .foregroundStyle(theme.colors.text.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !word.partOfSpeech.isEmpty {
                Text(word.partOfSpeech).studyText(.subheadline, secondary: true)
            }
            Text(word.meaning).studyText(.body)
            if !word.conjugation.isEmpty {
                Text(word.conjugation).studyText(.subheadline, secondary: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The word as written, with its reading and its dictionary form where they add anything.
    static func heading(for word: WordNote) -> String {
        var heading = word.surface
        if !word.reading.isEmpty, word.reading != word.surface {
            heading += " (\(word.reading))"
        }
        if !word.dictionaryForm.isEmpty, word.dictionaryForm.caseInsensitiveCompare(word.surface) != .orderedSame {
            heading += ", from \(word.dictionaryForm)"
        }
        return heading
    }

    private func characterNote(_ character: CharacterNote) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
            Text("\(character.character)  \(character.meanings.joined(separator: ", "))").studyText(.body.weight(.semibold))
            let readings = (character.onReadings + character.kunReadings).joined(separator: "、")
            if !readings.isEmpty {
                Text(readings).studyText(.subheadline, secondary: true)
            }
            ForEach(Array(character.commonWords.enumerated()), id: \.offset) { _, word in
                Text(word).studyText(.subheadline, secondary: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Text in study mode follows the reader's text size setting, which the theme's own fixed
/// sizes do not: an explanation is for reading, and may be read at any size.
private struct StudyTextModifier: ViewModifier {
    @Environment(\.theme) private var theme
    let font: Font
    let secondary: Bool

    func body(content: Content) -> some View {
        content
            .font(font)
            .foregroundStyle(secondary ? theme.colors.text.secondary : theme.colors.text.primary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private extension View {
    func studyText(_ font: Font, secondary: Bool = false) -> some View {
        modifier(StudyTextModifier(font: font, secondary: secondary))
    }
}
