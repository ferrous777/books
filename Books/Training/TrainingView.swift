import Charts
import SwiftUI
import SwiftUIKit

/// Speed-reading training: the exercises, and how the reader is getting on.
struct TrainingView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(TrainingStore.self) private var training
    @Environment(LibraryStore.self) private var library
    @State private var passage: Passage?

    /// The book open in the window training was started from, if any.
    var selectedBookID: Book.ID?

    /// The book passages come from: the selected one, or else the most recent.
    private var book: Book? {
        library.book(preferring: selectedBookID)
    }

    var body: some View {
        NavigationStack {
            List {
                Section("Progress") {
                    ProgressSummary()
                }
                Section {
                    ReadingSummary()
                } header: {
                    Text("Reading")
                } footer: {
                    Text("Counted while a book is open in front of you. Speed is measured from the pages you turn yourself, not from reading aloud.")
                }
                Section {
                    ForEach(Exercise.allCases) { exercise in
                        NavigationLink(value: exercise) {
                            Label {
                                VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                                    Text(exercise.title).textStyle(.bodyEmphasis)
                                    Text(exercise.summary).textStyle(.caption, color: .secondary)
                                }
                            } icon: {
                                Image(systemName: exercise.symbol)
                                    .foregroundStyle(theme.colors.icon.primary)
                            }
                        }
                        .accessibilityIdentifier("training.\(exercise.rawValue)")
                    }
                } header: {
                    Text("Exercises")
                } footer: {
                    Text(book.map { "Passages come from \($0.title), from where you are reading." }
                         ?? "Add a book to practise on its text. Until then, exercises use a built-in passage.")
                }
            }
            .navigationTitle("Training")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: Exercise.self) { exercise in
                // The list is disabled until the passage has loaded, so there is always one here.
                let passage = passage ?? .sample
                switch exercise {
                case .pacer, .chunking, .noRegression:
                    GuidedReadingView(exercise: exercise, passage: passage, speed: training.suggestedSpeed)
                case .peripheral:
                    PeripheralDrillView(passage: passage)
                case .timedDrill:
                    TimedDrillView(passage: passage)
                }
            }
            .disabled(passage == nil)
            .task { await loadPassage() }
        }
    }

    /// A passage from the book being read, or the built-in one.
    private func loadPassage() async {
        guard passage == nil else { return }
        if let book, let text = try? await library.text(for: book) {
            // Off the main actor: making a passage splits the whole book into words.
            let position = book.position
            let made = await Task.detached(priority: .userInitiated) {
                Passage.make(from: text, at: position)
            }.value
            passage = made.wordCount >= 60 ? made : .sample
        } else {
            passage = .sample
        }
    }
}

private struct ProgressSummary: View {
    @Environment(\.theme) private var theme
    @Environment(TrainingStore.self) private var training

    var body: some View {
        if training.records.isEmpty {
            Text("Do a timed reading first to measure your speed. The other exercises then pace you a little faster than that.")
                .textStyle(.body, color: .secondary)
        } else {
            VStack(alignment: .leading, spacing: theme.spacing.stack.regular) {
                HStack(alignment: .top) {
                    figure(training.currentSpeed.map { "\($0)" } ?? "—", "words a minute")
                    figure(training.effectiveSpeed.map { "\($0)" } ?? "—", "understood")
                    figure("\(training.streak())", training.streak() == 1 ? "day running" : "days running")
                }
                if training.timedReadings.count >= 2 {
                    Chart(Array(training.timedReadings.enumerated()), id: \.element.id) { number, record in
                        LineMark(x: .value("Reading", number + 1), y: .value("Words a minute", record.wordsPerMinute ?? 0))
                        PointMark(x: .value("Reading", number + 1), y: .value("Words a minute", record.wordsPerMinute ?? 0))
                    }
                    .foregroundStyle(theme.colors.fill.primary)
                    .chartXAxis(.hidden)
                    .frame(height: 120)
                    .accessibilityLabel("Words a minute in each timed reading")
                }
                if let span = training.bestSpan {
                    Text("Widest span caught: \(span) characters either side.")
                        .textStyle(.caption, color: .secondary)
                }
            }
            .padding(.vertical, theme.spacing.stack.tight)
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading) {
            Text(value).textStyle(.headline)
            Text(label).textStyle(.caption, color: .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Reading statistics: time read today and this week, pages, books finished and speed.
private struct ReadingSummary: View {
    @Environment(\.theme) private var theme
    @Environment(ReadingStatsStore.self) private var stats

    var body: some View {
        if !stats.hasAny {
            Text("Read a book and your time, pages and speed are kept here.")
                .textStyle(.body, color: .secondary)
        } else {
            let week = stats.week()
            VStack(alignment: .leading, spacing: theme.spacing.stack.regular) {
                HStack(alignment: .top) {
                    figure(ReadingSnapshot.duration(stats.day().seconds), "today")
                    figure(ReadingSnapshot.duration(week.reduce(0) { $0 + $1.day.seconds }), "this week")
                    figure("\(stats.streak())", stats.streak() == 1 ? "day running" : "days running")
                }
                HStack(alignment: .top) {
                    figure("\(stats.totalPages)", stats.totalPages == 1 ? "page read" : "pages read")
                    figure("\(stats.booksFinished)", stats.booksFinished == 1 ? "book finished" : "books finished")
                    figure(stats.wordsPerMinute.map { "\($0)" } ?? "—", "words a minute")
                }
                Chart(week, id: \.date) { entry in
                    BarMark(x: .value("Day", entry.date, unit: .day), y: .value("Minutes", entry.day.seconds / 60))
                }
                .foregroundStyle(theme.colors.fill.primary)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                    }
                }
                .frame(height: 100)
                .accessibilityLabel("Minutes read on each of the last seven days")
                Text("\(ReadingSnapshot.duration(stats.totalSeconds)) read in all." + (stats.charactersPerMinute.map { " Japanese: \($0) characters a minute." } ?? ""))
                    .textStyle(.caption, color: .secondary)
            }
            .padding(.vertical, theme.spacing.stack.tight)
            .accessibilityIdentifier("training.reading")
        }
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading) {
            Text(value).textStyle(.headline)
            Text(label).textStyle(.caption, color: .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The pacer, grouping and no-going-back exercises.
struct GuidedReadingView: View {
    @Environment(\.theme) private var theme
    @Environment(TrainingStore.self) private var training
    @State private var model: GuidedReadingModel
    @State private var saved = false

    init(exercise: Exercise, passage: Passage, speed: Int) {
        _model = State(initialValue: GuidedReadingModel(exercise: exercise, passage: passage, wordsPerMinute: speed))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    // Short blocks, so the view can keep the one under the guide in sight.
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(blocks, id: \.lowerBound) { block in
                            Text(styled(block))
                                .id(block.lowerBound)
                        }
                    }
                    .font(.system(size: 20, design: .serif))
                    .lineSpacing(8)
                    .padding(theme.spacing.inset.spacious)
                    .frame(maxWidth: 640, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("training.passage")
                }
                .onChange(of: currentBlock) { _, block in
                    withAnimation { proxy.scrollTo(block, anchor: .center) }
                }
            }
            Divider()
            VStack(spacing: theme.spacing.stack.regular) {
                ProgressView(value: model.progress)
                    .tint(theme.colors.fill.primary)
                if model.isFinished {
                    Text("Done at \(model.wordsPerMinute) words a minute.").textStyle(.bodyEmphasis)
                    Button("Again") { saved = false; model.start() }
                        .buttonStyle(.kind(.secondary, expandsHorizontally: false))
                } else {
                    HStack {
                        Button("Slower", systemImage: "minus") { model.changeSpeed(by: -1) }
                            .labelStyle(.iconOnly)
                        Text("\(model.wordsPerMinute) words a minute")
                            .monospacedDigit()
                            .frame(minWidth: 180)
                        Button("Faster", systemImage: "plus") { model.changeSpeed(by: 1) }
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.kind(.secondary, size: .small, expandsHorizontally: false))
                    Button(model.isRunning ? "Pause" : (model.index == 0 ? "Start" : "Carry on")) {
                        model.isRunning ? model.pause() : model.start()
                    }
                    .buttonStyle(.kind(.primary, expandsHorizontally: false))
                    .keyboardShortcut(.space, modifiers: [])
                    .accessibilityIdentifier("training.start")
                }
            }
            .padding(theme.spacing.inset.spacious)
        }
        .background(theme.colors.background.canvas)
        .navigationTitle(model.exercise.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.isFinished) { _, finished in
            if finished, !saved, let record = model.record() {
                training.add(record)
                saved = true
            }
        }
        .onDisappear { model.pause() }
    }

    private static let blockLength = 30

    /// The passage in runs of thirty words.
    private var blocks: [Range<Int>] {
        stride(from: 0, to: model.passage.wordCount, by: Self.blockLength).map {
            $0..<min($0 + Self.blockLength, model.passage.wordCount)
        }
    }

    /// The start of the block under the guide.
    private var currentBlock: Int {
        min(model.index, max(model.passage.wordCount - 1, 0)) / Self.blockLength * Self.blockLength
    }

    private func styled(_ block: Range<Int>) -> AttributedString {
        var result = AttributedString()
        for index in block {
            let word = model.passage.words[index]
            var piece = AttributedString(word + " ")
            switch model.state(ofWord: index) {
            case .ahead:
                piece.foregroundColor = theme.colors.text.primary
            case .current:
                piece.foregroundColor = theme.colors.text.onPrimary
                piece.backgroundColor = theme.colors.fill.primary
            case .passed:
                piece.foregroundColor = theme.colors.text.secondary
            case .hidden:
                piece.foregroundColor = .clear
            }
            result.append(piece)
        }
        return result
    }
}

/// Timed reading with comprehension questions.
struct TimedDrillView: View {
    @Environment(\.theme) private var theme
    @Environment(TrainingStore.self) private var training
    @State private var model: TimedDrillModel
    @State private var saved = false

    init(passage: Passage) {
        var generator = SystemRandomNumberGenerator()
        _model = State(initialValue: TimedDrillModel(
            passage: passage, questions: Comprehension.questions(for: passage, using: &generator)))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.spacing.stack.loose) {
                switch model.stage {
                case .ready:
                    Text("Read the passage at a pace you can follow, then tap Finished. Questions come after, so read to understand.")
                        .textStyle(.body)
                    Button("Start reading") { model.startReading() }
                        .buttonStyle(.kind(.primary))
                        .accessibilityIdentifier("training.start")
                case .reading:
                    Text(model.passage.text)
                        .font(.system(size: 20, design: .serif))
                        .lineSpacing(8)
                        .foregroundStyle(theme.colors.text.primary)
                    Button("Finished") { model.finishReading() }
                        .buttonStyle(.kind(.primary))
                        .accessibilityIdentifier("training.finished")
                case .questions:
                    ForEach(model.questions) { question in
                        VStack(alignment: .leading, spacing: theme.spacing.stack.regular) {
                            Text(question.prompt).textStyle(.body)
                            ForEach(Array(question.choices.enumerated()), id: \.element) { number, choice in
                                Button(choice) { model.answer(question, with: choice) }
                                    .buttonStyle(.kind(model.answers[question.id] == choice ? .primary : .outlined, size: .small))
                                    .accessibilityIdentifier("training.choice.\(question.id).\(number)")
                            }
                        }
                    }
                case .done where !model.isBelievable:
                    Text("That was too quick to count").textStyle(.headline)
                    Text("Finished came after only a moment, so this reading was not saved. Go back and try again, reading the whole passage.")
                        .textStyle(.body, color: .secondary)
                case .done:
                    Text("\(model.wordsPerMinute) words a minute").textStyle(.headline)
                    if !model.questions.isEmpty {
                        Text("\(model.questions.filter { model.answers[$0.id] == $0.answer }.count) of \(model.questions.count) questions right.")
                            .textStyle(.body)
                        ForEach(model.questions.filter { model.answers[$0.id] != $0.answer }) { question in
                            Text("\(question.prompt)\nThe word was “\(question.answer)”.")
                                .textStyle(.caption, color: .secondary)
                        }
                    }
                }
            }
            .padding(theme.spacing.inset.spacious)
            .frame(maxWidth: 640, alignment: .leading)
        }
        .background(theme.colors.background.canvas)
        .navigationTitle(Exercise.timedDrill.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.stage) { _, stage in
            if stage == .done, !saved, let record = model.record() {
                training.add(record)
                saved = true
            }
        }
    }
}

/// The span drill.
struct PeripheralDrillView: View {
    @Environment(\.theme) private var theme
    @Environment(TrainingStore.self) private var training
    @State private var model: PeripheralDrillModel
    @State private var saved = false

    private static let fontSize: CGFloat = 22
    /// The width of one character of the flashed words, which are set in a monospaced font.
    private static let characterWidth = ("m" as NSString)
        .size(withAttributes: [.font: UIFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)]).width

    init(passage: Passage) {
        _model = State(initialValue: PeripheralDrillModel(passage: passage))
    }

    var body: some View {
        VStack(spacing: theme.spacing.stack.loose) {
            Text("Round \(min(max(model.roundNumber, 1), PeripheralDrillModel.roundCount)) of \(PeripheralDrillModel.roundCount)")
                .textStyle(.caption, color: .secondary)

            HStack(spacing: 0) {
                Text(model.stage == .flashing ? model.round?.left ?? "" : "")
                    .frame(maxWidth: .infinity, alignment: .trailing)
                Text("•")
                    .foregroundStyle(theme.colors.feedback.danger.onSurface)
                    .padding(.horizontal, CGFloat(model.round?.span ?? 4) * PeripheralDrillModel.pointsPerSpan)
                Text(model.stage == .flashing ? model.round?.right ?? "" : "")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.system(size: Self.fontSize, design: .monospaced))
            .foregroundStyle(theme.colors.text.primary)
            .frame(height: 80)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                model.limitSpan(to: PeripheralDrillModel.widestSpan(fitting: width, characterWidth: Self.characterWidth))
            }
            .accessibilityHidden(true)

            switch model.stage {
            case .ready:
                Text("Keep your eyes on the dot.").textStyle(.body, color: .secondary)
                Button(model.roundNumber == 0 ? "Start" : "Next") { Task { await model.flashNext() } }
                    .buttonStyle(.kind(.primary, expandsHorizontally: false))
                    .accessibilityIdentifier("training.start")
            case .flashing:
                Text(" ").textStyle(.body)
            case .choosing:
                Text("Which two words did you see?").textStyle(.body)
                ForEach(model.round?.choices ?? [], id: \.self) { choice in
                    Button(choice) { model.choose(choice) }
                        .buttonStyle(.kind(.outlined, size: .small))
                }
            case .done:
                Text("\(model.correct) of \(PeripheralDrillModel.roundCount) caught").textStyle(.headline)
                Text("Widest span: \(model.bestSpan) characters either side.").textStyle(.body, color: .secondary)
            }
            Spacer()
        }
        .padding(theme.spacing.inset.spacious)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .background(theme.colors.background.canvas)
        .navigationTitle(Exercise.peripheral.title)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.stage) { _, stage in
            if stage == .done, !saved, let record = model.record() {
                training.add(record)
                saved = true
            }
        }
    }
}
