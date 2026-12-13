import SwiftUI
import SwiftUIKit

/// Focus mode: one word or phrase at a time in the middle of the screen.
struct FocusView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("focus.wordsPerMinute") private var savedSpeed = 300
    @AppStorage("focus.phraseLength") private var savedPhraseLength = 1
    @State private var model = FocusModel()

    let title: String
    let text: String
    let startOffset: Int
    /// The book's language as a BCP 47 code, when known.
    var language: String?
    /// Called with the reader's new place when focus mode closes.
    let onClose: (Int) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: theme.spacing.stack.loose) {
                Spacer()
                FocusPhraseView(phrase: model.phrase.map(\.text), isJapanese: model.isJapanese)
                    .frame(maxWidth: .infinity)
                    .frame(height: 120)
                    .contentShape(Rectangle())
                    .onTapGesture { model.toggle() }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityHint(model.isPlaying ? "Pauses" : "Plays")
                Spacer()
                progress
                controls
            }
            .padding(theme.spacing.inset.spacious)
            .background(theme.colors.background.canvas)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { close() }
                }
            }
        }
        .task {
            model.setSpeed(savedSpeed)
            model.setPhraseLength(savedPhraseLength)
            await model.load(text: text, at: startOffset, language: language)
        }
        .onChange(of: model.wordsPerMinute) { _, speed in savedSpeed = speed }
        .onChange(of: model.phraseLength) { _, length in savedPhraseLength = length }
        // Words must not go by while the screen is locked or the app is out of sight.
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.pause() }
        }
        .onDisappear { model.pause() }
    }

    private var progress: some View {
        VStack(spacing: theme.spacing.stack.tight) {
            ProgressView(value: model.progress)
                .tint(theme.colors.fill.primary)
                .accessibilityLabel("Progress through the book")
            HStack {
                Text(model.progress, format: .percent.precision(.fractionLength(0)))
                Spacer()
                Text("\(model.minutesLeft) min left")
            }
            .font(theme.typography.app.meta.font)
            .foregroundStyle(theme.colors.text.secondary)
        }
    }

    private var controls: some View {
        VStack(spacing: theme.spacing.stack.regular) {
            HStack(spacing: theme.spacing.stack.loose) {
                Button("Back a sentence", systemImage: "backward.end") { model.backToSentenceStart() }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button(model.isPlaying ? "Pause" : "Play", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
                    model.toggle()
                }
                .keyboardShortcut(.space, modifiers: [])
                .font(.largeTitle)
                .accessibilityIdentifier("focus.playPause")
                Button("Forward", systemImage: "forward.end") { model.step(by: 1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
            }
            .labelStyle(.iconOnly)
            .font(.title2)
            .foregroundStyle(theme.colors.text.primary)

            HStack {
                Button("Slower", systemImage: "minus") { model.changeSpeed(by: -1) }
                    .keyboardShortcut(.downArrow, modifiers: [])
                    .disabled(model.wordsPerMinute <= FocusModel.speeds.lowerBound)
                Text(model.isJapanese
                     ? "\(model.charactersPerMinute) characters a minute"
                     : "\(model.wordsPerMinute) words a minute")
                    .monospacedDigit()
                    .frame(minWidth: 190)
                    .accessibilityIdentifier("focus.speed")
                Button("Faster", systemImage: "plus") { model.changeSpeed(by: 1) }
                    .keyboardShortcut(.upArrow, modifiers: [])
                    .disabled(model.wordsPerMinute >= FocusModel.speeds.upperBound)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.kind(.secondary, size: .small, expandsHorizontally: false))

            Stepper(
                value: Binding(get: { model.phraseLength }, set: { model.setPhraseLength($0) }),
                in: FocusModel.phraseLengths
            ) {
                Text(model.phraseLength == 1 ? "1 word at a time" : "\(model.phraseLength) words at a time")
            }
            .frame(maxWidth: 360)
        }
        .font(theme.typography.app.body.font)
        .foregroundStyle(theme.colors.text.primary)
    }

    private func close() {
        model.pause()
        onClose(model.offset)
        dismiss()
    }
}

/// Draws the phrase so the focus letter of a single word always sits at the same spot,
/// marked in the theme's accent colour. Phrases of several words are simply centred.
private struct FocusPhraseView: View {
    @Environment(\.theme) private var theme
    let phrase: [String]
    /// Japanese words are written without spaces between them.
    var isJapanese = false

    private var separator: String { isJapanese ? "" : " " }

    private var font: Font {
        .system(size: phrase.count > 2 ? 34 : 44, weight: .regular, design: .serif)
    }

    var body: some View {
        Group {
            if phrase.count == 1, let word = phrase.first {
                let characters = Array(word)
                let pivot = FocusText.focusLetterIndex(in: word)
                HStack(spacing: 0) {
                    Text(String(characters[..<pivot]))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                    Text(String(characters[pivot]))
                        .foregroundStyle(theme.colors.feedback.danger.onSurface)
                    Text(String(characters[(pivot + 1)...]))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .foregroundStyle(theme.colors.text.primary)
            } else {
                Text(phrase.joined(separator: separator))
                    .foregroundStyle(theme.colors.text.primary)
                    .multilineTextAlignment(.center)
            }
        }
        .font(font)
        .lineLimit(1)
        .minimumScaleFactor(0.4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(phrase.joined(separator: separator))
        .accessibilityIdentifier("focus.phrase")
    }
}
