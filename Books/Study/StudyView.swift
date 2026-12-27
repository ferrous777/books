import AIKit
import LanguageKit
import LanguageKitDictionary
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
    /// The kanji of this sentence whose origins the reader has opened.
    @State private var openKanji: Set<String> = []

    private let title: String
    private let text: String
    private let startOffset: Int
    /// The book's language as a BCP 47 code, where its source says.
    private let language: String?
    /// Called with the reader's new place when study mode closes.
    private let onClose: (Int) -> Void

    init(
        bookID: String, title: String, text: String, startOffset: Int, language: String? = nil,
        readAloud: ReadAloudModel, lessons: LessonStore, onClose: @escaping (Int) -> Void
    ) {
        self.title = title
        self.text = text
        self.startOffset = startOffset
        self.language = language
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
        .task { model.load(text: text, at: startOffset, language: language) }
        .onChange(of: model.sentence) { openKanji = [] }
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
                    "It explains English and Japanese for now, and this book looks to be in \(StudyLanguage.name(code: $0))."
                } ?? "It explains English and Japanese for now, and this book's language could not be told.")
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
                            StudySentenceView(
                                text: model.sentenceText, spokenWord: model.spokenWord,
                                languageCode: model.language.rawValue)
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
                ProgressView(model.language == .japanese ? "Writing the translation and grammar lesson" : "Writing the explanation")
                    .font(.body)
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("study.loading")
                dictionaryNotes
            case .ready(let lesson):
                dictionaryProblem
                LessonView(lesson: lesson, language: model.language, gloss: model.gloss, openKanji: $openKanji)
                rejection
            case .unavailable(let reason):
                problem(
                    title: StudyMessage.title(for: reason),
                    detail: StudyMessage.detail(for: reason) + " " + (model.gloss == nil
                        ? "You can still listen to each sentence."
                        : "You can still listen to each sentence, and its words and kanji are explained from the dictionary."),
                    symbol: "sparkles.slash")
                dictionaryNotes
            case .failed(let message):
                problem(title: "This sentence could not be explained", detail: message, symbol: "exclamationmark.triangle")
                dictionaryNotes
            case nil:
                EmptyView()
            }
        }
    }

    /// For a Japanese sentence, its words and kanji from the dictionary, which need no
    /// model: shown while the lesson is being written, and when it cannot be.
    @ViewBuilder
    private var dictionaryNotes: some View {
        dictionaryProblem
        if let gloss = model.gloss {
            LessonView(lesson: nil, language: model.language, gloss: gloss, openKanji: $openKanji)
        }
    }

    /// Says so when a Japanese book has no dictionary to explain its words from.
    @ViewBuilder
    private var dictionaryProblem: some View {
        if let problem = model.dictionaryProblem {
            VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                Label("The Japanese dictionary can't be used", systemImage: "character.book.closed")
                    .studyText(.body.weight(.semibold))
                Text(StudyMessage.detail(for: problem)).studyText(.body, secondary: true)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("study.dictionaryProblem")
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
            Text(model.gloss == nil
                 ? "Explanations are written on this device by Apple Intelligence and can be wrong."
                 : "Meanings and kanji notes come from the JMdict and KANJIDIC dictionaries. The translation, the notes marked “here” and the grammar are written on this device by Apple Intelligence and can be wrong.")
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

    /// What to tell the reader when the bundled Japanese dictionary cannot be used.
    static func detail(for problem: JapaneseDictionary.Failure) -> String {
        switch problem {
        case .missing:
            "It is missing from this copy of the app, so the words and kanji of each sentence can't be looked up. Installing the app again should put it back."
        case .unreadable:
            "It could not be read, so the words and kanji of each sentence can't be looked up. Installing the app again should put it right."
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
    /// The sentence's language as a BCP 47 code, so Japanese is set in Japanese forms of
    /// the characters it shares with Chinese, and read by VoiceOver as Japanese.
    var languageCode: String?

    var body: some View {
        Text(attributed)
            .font(.system(.title2, design: .serif))
            .environment(\.locale, languageCode.map(Locale.init(identifier:)) ?? .current)
            .foregroundStyle(theme.colors.text.primary)
            .lineSpacing(6)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
            .accessibilityLabel(text)
            .accessibilityIdentifier("study.sentence")
    }

    private var attributed: AttributedString {
        var attributed = AttributedString(text)
        if let languageCode {
            attributed.languageIdentifier = languageCode
        }
        if let spokenWord,
           let range = Range(NSRange(location: spokenWord.lowerBound, length: spokenWord.count), in: text),
           let lower = AttributedString.Index(range.lowerBound, within: attributed),
           let upper = AttributedString.Index(range.upperBound, within: attributed) {
            attributed[lower..<upper].foregroundColor = theme.colors.feedback.danger.onSurface
        }
        return attributed
    }
}

/// One sentence's explanation: what it says, its hard words, and its grammar. For a
/// Japanese sentence the words and kanji come from the dictionary, with the model's notes
/// on how each word is used here added to them.
struct LessonView: View {
    @Environment(\.theme) private var theme
    /// What the model wrote. `nil` when only the dictionary's notes are there to show.
    let lesson: SentenceLesson?
    let language: TextLanguage
    /// The dictionary's notes on a Japanese sentence.
    var gloss: SentenceGloss?
    /// The kanji whose origins are open.
    @Binding var openKanji: Set<String>

    var body: some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.loose) {
            if let lesson, !lesson.translation.isEmpty {
                section(language == .english ? "In plain English" : "Translation") {
                    Text(lesson.translation).studyText(.body)
                }
            }
            if let gloss {
                let merged = Self.rows(for: gloss, lesson: lesson)
                if !merged.rows.isEmpty || !merged.others.isEmpty {
                    section("Words") {
                        ForEach(Array(merged.rows.enumerated()), id: \.offset) { _, row in
                            dictionaryWord(row)
                        }
                        ForEach(Array(merged.others.enumerated()), id: \.offset) { _, word in
                            wordNote(word)
                        }
                    }
                }
                let others = Self.charactersOutsideDictionary(gloss: gloss, lesson: lesson)
                if !gloss.kanji.isEmpty || !others.isEmpty {
                    section("Kanji") {
                        ForEach(Array(gloss.kanji.enumerated()), id: \.offset) { _, kanji in
                            kanjiNote(kanji)
                        }
                        ForEach(Array(others.enumerated()), id: \.offset) { _, character in
                            characterNote(character)
                        }
                    }
                }
            } else if let lesson {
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
            }
            if let lesson, !lesson.grammar.isEmpty {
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
            if let lesson, gloss == nil, lesson.words.isEmpty, lesson.grammar.isEmpty, lesson.characters.isEmpty {
                Text("No hard words or constructions were picked out in this sentence.")
                    .studyText(.subheadline, secondary: true)
            }
        }
        .accessibilityIdentifier(lesson == nil ? "study.dictionaryNotes" : "study.lesson")
    }

    // MARK: - Japanese: the dictionary's notes

    /// A word of a Japanese sentence as it is shown: the dictionary's entry, with what
    /// the model said of the word in this sentence.
    struct WordRow: Equatable {
        var heading: String
        var partOfSpeech: String
        /// From the dictionary. Empty for a word it lacks.
        var meanings: [String]
        /// The model's note on what the word means in this sentence. Empty when it wrote
        /// none, or nothing beyond the dictionary's meaning.
        var inContext: String
        /// The model's note on how the word is conjugated here.
        var conjugation: String
    }

    /// Puts the dictionary's words together with the model's notes on the same words.
    /// The dictionary decides which words are listed and what they mean; a note of the
    /// model's on a word the dictionary's list lacks is kept, and shown after them.
    static func rows(for gloss: SentenceGloss, lesson: SentenceLesson?) -> (rows: [WordRow], others: [WordNote]) {
        var notes = lesson?.words ?? []
        // What the model said of the words that found their place in the list.
        var shown = Set<String>()
        let rows = gloss.words.map { word in
            let match = notes.firstIndex { $0.surface == word.surface }
                ?? notes.firstIndex { note in word.entry.map { !note.dictionaryForm.isEmpty && note.dictionaryForm == $0.term } ?? false }
            let note = match.map { notes.remove(at: $0) }
            if let note { shown.insert(note.meaning) }

            var heading = word.surface
            let reading = word.reading.isEmpty && SentenceGloss.containsKanji(word.surface) ? (note?.reading ?? "") : word.reading
            if !reading.isEmpty, reading != word.surface { heading += " (\(reading))" }
            if let entry = word.entry, entry.term != word.surface {
                heading += ", from \(entry.term)"
                if !entry.reading.isEmpty { heading += " (\(entry.reading))" }
            }
            let meanings = word.entry?.meanings ?? []
            let said = note?.meaning.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let repeats = Self.repeats(said, meanings)
            return WordRow(
                heading: heading,
                partOfSpeech: word.entry.map(\.partOfSpeech) ?? note?.partOfSpeech ?? "",
                meanings: meanings,
                inContext: repeats ? "" : said,
                conjugation: note?.conjugation.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        }
        // A word that comes twice in the sentence is listed once; the model's second note
        // on it is shown only if it says something the first did not.
        let listed = Set(gloss.words.map(\.surface))
        let others = notes.filter { note in
            guard listed.contains(note.surface) else { return true }
            let entry = gloss.words.first { $0.surface == note.surface }?.entry
            return !shown.contains(note.meaning) && !repeats(note.meaning, entry?.meanings ?? [])
        }
        return (rows, others)
    }

    /// True when what the model said a word means is only the dictionary's meanings again,
    /// whole or in part: the model is given them, and often hands them back.
    static func repeats(_ said: String, _ meanings: [String]) -> Bool {
        let parts = said.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        let known = Set(meanings.map { $0.lowercased() })
        return parts.allSatisfy(known.contains)
    }

    /// The model's notes on characters the dictionary has nothing on. Where the
    /// dictionary has the kanji, its entry is the one shown.
    static func charactersOutsideDictionary(gloss: SentenceGloss, lesson: SentenceLesson?) -> [CharacterNote] {
        let known = Set(gloss.kanji.map(\.literal))
        return (lesson?.characters ?? []).filter { !known.contains($0.character) }
    }

    private func dictionaryWord(_ row: WordRow) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
            Text(row.heading)
                .font(.system(.body, design: .serif).weight(.semibold))
                .foregroundStyle(theme.colors.text.primary)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.locale, Locale(identifier: "ja"))
            if !row.partOfSpeech.isEmpty {
                Text(row.partOfSpeech).studyText(.subheadline, secondary: true)
            }
            if row.meanings.isEmpty, row.inContext.isEmpty {
                Text("Not in the dictionary. It may be a name.").studyText(.body, secondary: true)
            } else if !row.meanings.isEmpty {
                Text(row.meanings.joined(separator: "; ")).studyText(.body)
            }
            if !row.inContext.isEmpty {
                Text("Here: \(row.inContext)").studyText(.body)
            }
            if !row.conjugation.isEmpty {
                Text(row.conjugation).studyText(.subheadline, secondary: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func kanjiNote(_ kanji: KanjiDetail) -> some View {
        VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
            VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                HStack(alignment: .firstTextBaseline, spacing: theme.spacing.stack.regular) {
                    Text(kanji.literal)
                        .font(.system(.title, design: .serif))
                        .foregroundStyle(theme.colors.text.primary)
                        .environment(\.locale, Locale(identifier: "ja"))
                    Text(kanji.meanings.joined(separator: ", ")).studyText(.body.weight(.semibold))
                }
                if !kanji.onReadings.isEmpty {
                    Text("On: \(kanji.onReadings.joined(separator: "、"))").studyText(.subheadline, secondary: true)
                }
                if !kanji.kunReadings.isEmpty {
                    Text("Kun: \(kanji.kunReadings.joined(separator: "、"))").studyText(.subheadline, secondary: true)
                }
                if let facts = Self.facts(about: kanji) {
                    Text(facts).studyText(.subheadline, secondary: true)
                }
                ForEach(Array(kanji.commonWords.enumerated()), id: \.offset) { _, word in
                    Text(Self.line(for: word)).studyText(.subheadline)
                }
            }
            .accessibilityElement(children: .combine)
            KanjiHistorySection(kanji: kanji, openKanji: $openKanji)
        }
    }

    /// When a kanji is taught, how many strokes it has and its test level, as far as the
    /// dictionary knows them.
    static func facts(about kanji: KanjiDetail) -> String? {
        var facts: [String] = []
        switch kanji.grade {
        case .some(1...6): facts.append("Taught in year \(kanji.grade ?? 0)")
        case .some(8): facts.append("Taught in secondary school")
        case .some(9), .some(10): facts.append("Used in names")
        default: break
        }
        if let strokes = kanji.strokes {
            facts.append(strokes == 1 ? "1 stroke" : "\(strokes) strokes")
        }
        if let level = kanji.jlpt {
            // KANJIDIC records the test's four levels as they were before 2010.
            facts.append("JLPT level \(level) of the old four")
        }
        return facts.isEmpty ? nil : facts.joined(separator: " · ")
    }

    /// A common word using a kanji, as "先輩 (せんぱい): senior".
    static func line(for word: KanjiDetail.Word) -> String {
        var line = word.word
        if !word.reading.isEmpty { line += " (\(word.reading))" }
        if !word.meaning.isEmpty { line += ": \(word.meaning)" }
        return line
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

extension View {
    /// Text in study mode; see `StudyTextModifier`.
    func studyText(_ font: Font, secondary: Bool = false) -> some View {
        modifier(StudyTextModifier(font: font, secondary: secondary))
    }
}
