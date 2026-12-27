import SpeechKit
import SpeechKitUI
import SwiftUI
import SwiftUIKit

/// The paged reading view for one book. One page on iPhone and in portrait; a two-page
/// spread on a wide screen.
struct ReaderView: View {
    @Environment(\.theme) private var theme
    @Environment(LibraryStore.self) private var library
    @Environment(ReadAloudModel.self) private var readAloud
    @Environment(MarkStore.self) private var marks
    @Environment(ReadingStatsStore.self) private var stats
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.lessonStore) private var lessons
    @AppStorage("reader.fontSize") private var fontSize = 19.0
    @AppStorage("reader.furigana") private var showsFurigana = true
    @AppStorage("reader.vertical") private var prefersVertical = false
    /// Whether the reader last chose to have books read aloud. Opening a book carries on reading it.
    @AppStorage("reader.readAloud") private var prefersReadingAloud = false
    /// The reading this screen started. Reopening a book can make a new screen for it before
    /// the old one is gone; the old one must not stop the new one's reading as it goes.
    @State private var startedReading: UUID?
    @State private var model: ReaderModel
    @State private var turnsForward = true
    @State private var isFocusing = false
    @State private var isStudying = false
    @State private var isChoosingVoice = false
    @State private var lookedUp: LookedUpWord?
    /// Whether looking a word up paused the voice, so closing the definition carries on.
    @State private var resumesAfterLookUp = false
    @State private var isLongPressing = false
    @State private var isShowingMarks = false
    /// Times the reading done here, for the reading statistics.
    @State private var session = ReadingSession()
    @State private var isOnScreen = false
    /// The highlight whose note is being written.
    @State private var notedMark: Mark?

    private let book: Book

    init(book: Book, library: LibraryStore) {
        self.book = book
        _model = State(initialValue: ReaderModel(bookID: book.id, library: library))
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = SpreadLayout(container: proxy.size, margin: theme.spacing.inset.spacious)
            content(layout)
                .onChange(of: layout, initial: true) { _, layout in apply(layout) }
                .onChange(of: style) { _, _ in apply(layout) }
        }
        .background(theme.colors.background.canvas)
        .navigationTitle(book.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .task {
            await loadAndResume()
        }
        // The text of a book that could not be opened has arrived, as when the file of a book
        // synced from another device is opened here: open it without being asked.
        .onChange(of: library.textRevisions[book.id]) { _, _ in
            if model.state == .failed { Task { await loadAndResume() } }
        }
        .onDisappear {
            // Off screen first, so this screen doesn't take the reading up again below.
            isOnScreen = false
            if isReadingAloud, readAloud.readingID == startedReading { readAloud.stop(leaving: true) }
        }
        // Going from one book to another, this screen can open while the last one is still
        // reading. When that one closes and stops, this one carries on with its own book.
        .onChange(of: readAloud.isActive) { _, active in
            if !active, readAloud.endedByLeaving { resumeReadingAloud() }
        }
        .onAppear { isOnScreen = true }
        // Counted here as well as below: a reader that is closed is gone before it can be
        // told that it is no longer being read.
        .onDisappear {
            isOnScreen = false
            endReading()
        }
        .onChange(of: isBeingRead, initial: true) { _, reading in
            if reading {
                session.begin(at: .now, spread: spreadOnScreen, isReadAloud: isReadingAloud)
            } else {
                endReading()
            }
        }
        // The reader went somewhere other than on to the next page: back, to a bookmark or a
        // tapped word, or the pages were laid out again. Page turns are noted where they are made.
        .onChange(of: spreadOnScreen) { _, spread in
            guard session.spread != spread else { return }
            stats.record(session.moved(to: spread, isReadAloud: isReadingAloud, at: .now), isJapanese: model.isJapanese)
        }
        .onChange(of: isReadingAloud) { _, reading in
            if reading { session.readAloudStarted() }
        }
        .sheet(isPresented: $isChoosingVoice) { voiceSheet }
        .sheet(isPresented: $isShowingMarks) {
            MarksView(bookID: book.id, text: model.text, pageNumber: { model.pageNumber(containing: $0) }) { mark in
                // The voice would carry on from where it was; the reader has gone elsewhere.
                if isReadingAloud { readAloud.stop() }
                model.moveCursor(to: mark.start)
            }
        }
        .sheet(item: $notedMark) { mark in
            NoteEditor(mark: mark, quote: MarkText.excerpt(for: mark, in: model.text))
        }
        .alert("Reading aloud stopped", isPresented: voiceProblemIsShown, presenting: readAloud.voiceProblem(in: book.id)) { _ in
            Button("Try again") { toggleReadAloud() }
            Button("Choose a voice") { isChoosingVoice = true }
            Button("Cancel", role: .cancel) {}
        } message: { problem in
            Text("The voice's model (\(VoiceModelStatus.downloadSize)) could not be downloaded. \(problem)")
        }
        .sheet(item: $lookedUp, onDismiss: resumeAfterLookUp) { word in
            // The dictionary's own Done button closes it through UIKit, so clear the word
            // here too, or the same word could not be looked up again.
            DefinitionView(term: word.term)
                .onDisappear {
                    lookedUp = nil
                    resumeAfterLookUp()
                }
        }
        .fullScreenCover(isPresented: $isFocusing) {
            FocusView(title: book.title, text: model.text, startOffset: model.startOffset, language: model.language) { offset in
                model.moveCursor(to: offset)
            }
        }
        .fullScreenCover(isPresented: $isStudying) {
            StudyView(
                bookID: book.id, title: book.title, text: model.text, startOffset: model.startOffset,
                language: book.language, readAloud: readAloud, lessons: lessons
            ) { offset in
                model.moveCursor(to: offset)
            }
        }
    }

    @ViewBuilder
    private func content(_ layout: SpreadLayout) -> some View {
        switch model.state {
        case .loading:
            ProgressView("Opening book")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed where book.source.isFile:
            // There is nowhere to download a file of the reader's own from.
            ContentUnavailableView {
                Label("This book's file isn't on this device", systemImage: "doc.badge.arrow.up")
            } description: {
                Text("It was opened from a file on another device. Open the same file here, with Open a file in the library, and it carries on from your place.")
            }
            .accessibilityIdentifier("reader.fileMissing")
        case .failed:
            ContentUnavailableView {
                Label("Couldn't open this book", systemImage: "wifi.slash")
            } description: {
                Text("Its text is not on this device and could not be downloaded. Check your connection.")
            } actions: {
                Button("Try again") { Task { await model.load() } }
            }
        case .ready:
            VStack(spacing: 0) {
                pager(layout)
                footer
            }
        }
    }

    /// Shows the current spread and nothing else, so what is on screen always matches the
    /// reader's place, whatever the page size becomes. Tapping a word puts the cursor on
    /// it, and a long press also looks it up. To turn the page, swipe, tap a margin or use
    /// the arrows.
    private func pager(_ layout: SpreadLayout) -> some View {
        HStack(spacing: layout.gutter) {
            ForEach(pagesLeftToRight, id: \.self) { page in
                PageTextView(
                    text: model.text(onPage: page),
                    ruby: model.ruby(onPage: page),
                    style: style,
                    color: theme.colors.text.primary,
                    highlight: isReadingAloud ? nil : model.range(model.cursor, onPage: page),
                    spokenSentence: model.range(readAloud.sentenceRange(in: book.id), onPage: page),
                    spokenWord: model.range(readAloud.wordRange(in: book.id), onPage: page),
                    hasSpokenWord: readAloud.wordRange(in: book.id) != nil,
                    highlightColor: theme.colors.feedback.danger.onSurface,
                    marks: marks.highlights(in: book.id).compactMap { model.range($0.range, onPage: page) },
                    markColor: theme.colors.feedback.warning.onSurface)
                    .frame(width: layout.pageSize.width, height: layout.pageSize.height)
            }
        }
        .padding(.horizontal, layout.margin)
        .frame(width: layout.container.width, height: layout.pagerHeight, alignment: .topLeading)
        .id(model.spread)
        .transition(.push(from: turnsForward == isVertical ? .leading : .trailing))
        .contentShape(Rectangle())
        .onTapGesture { location in
            // The tap that ends a long press is part of the look-up, not a page turn.
            guard !isLongPressing else { return }
            if let word = word(at: location, layout) {
                select(word)
            } else {
                // The margin the reading came from goes back; the rest of the page goes on.
                let third = layout.container.width / 3
                let isBack = isVertical ? location.x > third * 2 : location.x < third
                turn(by: isBack ? -1 : 1)
            }
        }
        .gesture(
            LongPressAtLocation { location in
                isLongPressing = true
                lookUp(at: location, layout)
            } onLift: {
                isLongPressing = false
            }
        )
        .gesture(
            DragGesture(minimumDistance: 30).onEnded { drag in
                guard abs(drag.translation.width) > abs(drag.translation.height) else { return }
                // The page follows the finger: a vertical book's next page is to the left.
                turn(by: (drag.translation.width < 0) == isVertical ? -1 : 1)
            }
        )
        .clipped()
        .accessibilityIdentifier("reader.pages")
    }

    /// How this book's pages are set: Japanese books in their own way, with the reader's
    /// choice of furigana and of vertical writing.
    private var style: PageStyle {
        PageStyle(
            fontSize: fontSize, script: PageStyle.script(forLanguage: model.language),
            isVertical: isVertical, showsFurigana: showsFurigana)
    }

    /// True when the book is set in vertical writing, which only Japanese books can be.
    /// Its pages then run from right to left, and turn the other way.
    private var isVertical: Bool {
        model.isJapanese && prefersVertical
    }

    /// The pages of the spread as they sit on screen. A vertical book starts on the right.
    private var pagesLeftToRight: [Int] {
        let pages = model.pageIndexes(inSpread: model.spread)
        return isVertical ? pages.reversed() : pages
    }

    /// The word under a point in the pager.
    private func word(at location: CGPoint, _ layout: SpreadLayout) -> Range<Int>? {
        pagePoint(at: location, layout).flatMap { model.word(at: $0.point, onPage: $0.page) }
    }

    /// The page under a point in the pager, and the point measured from that page's corner.
    private func pagePoint(at location: CGPoint, _ layout: SpreadLayout) -> (page: Int, point: CGPoint)? {
        for (column, page) in pagesLeftToRight.enumerated() {
            let origin = layout.margin + CGFloat(column) * (layout.pageSize.width + layout.gutter)
            let point = CGPoint(x: location.x - origin, y: location.y)
            if CGRect(origin: .zero, size: layout.pageSize).contains(point) {
                return (page, point)
            }
        }
        return nil
    }

    /// Opens the word under a point in the system dictionary, and puts the cursor on it.
    /// While reading aloud the cursor stays with the voice: looking a word up doesn't move it.
    /// The voice pauses while the definition is open and carries on when it closes.
    /// A press with nothing to look up, such as on a dash, changes nothing.
    private func lookUp(at location: CGPoint, _ layout: SpreadLayout) {
        guard let hit = pagePoint(at: location, layout),
              let target = model.lookUp(at: hit.point, onPage: hit.page) else { return }
        if !isReadingAloud {
            model.moveCursor(to: target.range.lowerBound)
        } else if readAloud.isPlaying {
            readAloud.pause()
            resumesAfterLookUp = true
        }
        lookedUp = LookedUpWord(term: target.term)
    }

    /// Carries on reading aloud if looking a word up paused it. Reading the reader paused
    /// themselves stays paused.
    private func resumeAfterLookUp() {
        guard resumesAfterLookUp else { return }
        resumesAfterLookUp = false
        readAloud.resume()
    }

    /// Puts the cursor on a word. Reading aloud carries on from it; focus mode and study mode open at it.
    private func select(_ word: Range<Int>) {
        model.moveCursor(to: word.lowerBound)
        if isReadingAloud {
            readAloud.jump(to: word)
        }
    }

    private func turn(by spreads: Int) {
        turnsForward = spreads > 0
        notingPageTurn {
            withAnimation(.easeInOut(duration: 0.25)) {
                model.turn(by: spreads)
            }
        }
    }

    /// The spread showing, once the book has pages.
    private var spreadOnScreen: Int? {
        model.pages.isEmpty ? nil : model.spread
    }

    /// Makes a move that may turn the page, and if it turned to the very next spread, counts
    /// the pages that were showing as read. Only the reader's own page turns and those of
    /// reading aloud come through here; a jump that happens to land on the next spread does not.
    private func notingPageTurn(_ move: () -> Void) {
        let before = spreadOnScreen
        let read = model.rangeOnScreen
        let pages = model.pageIndexes(inSpread: model.spread).count
        move()
        guard let before, let read, model.spread == before + 1 else { return }
        let (sample, finishedBook) = session.turnedPage(
            to: model.spread, pagesRead: pages,
            units: ReadingSession.units(in: model.text, range: read, isJapanese: model.isJapanese),
            isLastSpread: model.spread == model.spreadCount - 1, isReadAloud: isReadingAloud, at: .now)
        stats.record(sample, isJapanese: model.isJapanese)
        if finishedBook {
            stats.markFinished(book.id)
            stats.refreshWidget()
        }
    }

    private var footer: some View {
        HStack {
            if isBookmarked {
                Image(systemName: "bookmark.fill")
                    .accessibilityLabel("Bookmarked")
                    .accessibilityIdentifier("reader.bookmarked")
            }
            Text("Page \(model.pageNumber) of \(model.pages.count)")
                .accessibilityIdentifier("reader.pageNumber")
            Spacer()
            if voiceDownload.isWaiting, let message = voiceDownload.message {
                Text(message)
                    .lineLimit(1)
                    .accessibilityIdentifier("reader.voiceDownload")
                Spacer()
            }
            Text((library.book(id: book.id) ?? book).progress, format: .percent.precision(.fractionLength(0)))
        }
        .font(theme.typography.app.meta.font)
        .foregroundStyle(theme.colors.text.secondary)
        .padding(.horizontal, theme.spacing.inset.spacious)
        .frame(height: SpreadLayout.footerHeight)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button(isReadingAloud ? "Stop reading aloud" : "Read aloud",
                   systemImage: isReadingAloud ? "speaker.slash" : "speaker.wave.2") {
                toggleReadAloud()
                prefersReadingAloud = isReadingAloud
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.state != .ready)
            Button("Focus mode", systemImage: "scope") {
                if isReadingAloud { readAloud.stop() }
                isFocusing = true
            }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(model.state != .ready)
            Button("Study mode", systemImage: "graduationcap") {
                // Study mode speaks through the same voice, so a reading stops first, whichever
                // window and book it is in.
                readAloud.stop()
                isStudying = true
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(model.state != .ready)
            // In a menu, so the book's title keeps its room on an iPhone.
            Menu(model.isJapanese ? "Text size and layout" : "Text size", systemImage: "textformat.size") {
                Button("Larger text", systemImage: "textformat.size.larger") {
                    fontSize = min(PageStyle.fontSizes.upperBound, fontSize + 1)
                }
                .keyboardShortcut("+", modifiers: .command)
                Button("Smaller text", systemImage: "textformat.size.smaller") {
                    fontSize = max(PageStyle.fontSizes.lowerBound, fontSize - 1)
                }
                .keyboardShortcut("-", modifiers: .command)
                if model.isJapanese {
                    Divider()
                    Toggle("Furigana", systemImage: "textformat.superscript", isOn: $showsFurigana)
                        .accessibilityHint("Shows the readings printed beside kanji")
                    Toggle("Vertical text", systemImage: "text.justify.trailing", isOn: $prefersVertical)
                        .accessibilityHint("Sets the page in columns read from top to bottom, right to left")
                }
            }
        }
        ToolbarItemGroup(placement: .bottomBar) {
            // The arrows point the way the pages lie: in a vertical book, on to the left.
            pageButton(forward: isVertical, symbol: "chevron.left", key: .leftArrow)
            Spacer()
            if isReadingAloud {
                Button(readAloud.isPlaying ? "Pause reading" : "Resume reading",
                       systemImage: readAloud.isPlaying ? "pause.fill" : "play.fill") {
                    readAloud.toggle()
                }
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityIdentifier("readAloud.playPause")
                Button("Voice and speed", systemImage: "person.wave.2") { isChoosingVoice = true }
            }
            marksMenu
            Spacer()
            pageButton(forward: !isVertical, symbol: "chevron.right", key: .rightArrow)
        }
    }

    /// Bookmarks the page, highlights the sentence the cursor or the voice is in, and
    /// opens the list of both.
    private var marksMenu: some View {
        Menu("Bookmarks and highlights", systemImage: isBookmarked ? "bookmark.fill" : "bookmark") {
            switch bookmarksOnScreen.count {
            case 0:
                Button("Bookmark this page", systemImage: "bookmark") {
                    if let range = model.rangeOnScreen { marks.addBookmark(at: range.lowerBound, in: book.id) }
                }
            case 1:
                Button("Remove bookmark", systemImage: "bookmark.slash") {
                    bookmarksOnScreen.first.map(marks.remove)
                }
            default:
                // Bigger pages can hold bookmarks that were pages apart. The reader picks
                // which to remove from the list, rather than losing them all to one tap.
                Button("Remove a bookmark…", systemImage: "bookmark.slash") { isShowingMarks = true }
            }
            if let offset = markOffset, let existing = marks.highlight(at: offset, in: book.id) {
                Button(existing.note == nil ? "Add a note" : "Edit note", systemImage: "square.and.pencil") {
                    notedMark = existing
                }
                Button("Remove highlight", systemImage: "highlighter", role: .destructive) {
                    marks.remove(existing)
                }
            } else if let sentence = markOffset.flatMap({ MarkText.sentence(at: $0, in: model.text, language: model.language) }) {
                Button("Highlight sentence", systemImage: "highlighter") {
                    marks.highlight(sentence, in: book.id)
                }
                Button("Highlight with a note", systemImage: "square.and.pencil") {
                    notedMark = marks.highlight(sentence, in: book.id)
                }
            } else {
                Button("Tap a word to highlight its sentence", systemImage: "highlighter") {}
                    .disabled(true)
            }
            Divider()
            Button("Show all", systemImage: "list.bullet") { isShowingMarks = true }
        }
        .disabled(model.state != .ready)
        .accessibilityIdentifier("reader.marks")
    }

    /// Where a highlight is made: at the voice while reading aloud, else at the cursor
    /// while its word is on screen. `nil` when the reader has not said where.
    private var markOffset: Int? {
        isReadingAloud ? readAloud.offset : model.cursorOnScreen?.lowerBound
    }

    /// The bookmarks on the pages showing.
    private var bookmarksOnScreen: [Mark] {
        model.rangeOnScreen.map { marks.bookmarks(in: $0, of: book.id) } ?? []
    }

    private var isBookmarked: Bool {
        !bookmarksOnScreen.isEmpty
    }

    private func pageButton(forward: Bool, symbol: String, key: KeyEquivalent) -> some View {
        Button(forward ? "Next page" : "Previous page", systemImage: symbol) { turn(by: forward ? 1 : -1) }
            .keyboardShortcut(key, modifiers: [])
            .disabled(forward ? model.spread >= model.spreadCount - 1 : model.spread == 0)
    }

    /// The language the voice reads in: the book's, or English when it cannot be told.
    private var speechLanguage: String {
        model.language ?? "en"
    }

    /// Shows why a reading stopped by itself, once, in the window whose book it was.
    private var voiceProblemIsShown: Binding<Bool> {
        Binding(
            get: { readAloud.voiceProblem(in: book.id) != nil },
            set: { if !$0 { readAloud.clearVoiceProblem() } })
    }

    /// True while the book's pages are in front of the reader: the book is open and showing,
    /// with no other screen over it, in an app that is in the foreground. Time spent so
    /// counts as reading.
    private var isBeingRead: Bool {
        isOnScreen && model.state == .ready && scenePhase == .active && !isFocusing && !isStudying
    }

    /// Counts the time on the page so far, and has the widget show the new figures. Does
    /// nothing when no reading is being timed.
    private func endReading() {
        stats.record(session.pause(at: .now), isJapanese: model.isJapanese)
        stats.refreshWidget()
    }

    /// True while this window's book is the one being read aloud.
    private var isReadingAloud: Bool {
        readAloud.isReading(book.id)
    }

    private func toggleReadAloud() {
        if isReadingAloud {
            readAloud.stop()
            return
        }
        readAloud.start(
            bookID: book.id, text: model.text, at: model.startOffset, language: speechLanguage,
            title: book.title, author: book.author,
            onMove: { [model] offset, jumped in
                let follow = { withAnimation(.easeInOut(duration: 0.25)) { model.follow(offset: offset, allowingBack: jumped) } }
                // The voice reaching the next page has read this one; a tap or a skip has not.
                if jumped { follow() } else { notingPageTurn(follow) }
            },
            onStop: { [model] offset in model.moveCursor(to: offset) })
        startedReading = readAloud.readingID
    }

    private func loadAndResume() async {
        await model.load()
        resumeReadingAloud()
    }

    /// Starts reading aloud on opening the book if the reader left reading aloud on. A voice
    /// already reading, as in another window, is left alone.
    private func resumeReadingAloud() {
        guard prefersReadingAloud, isOnScreen, model.state == .ready, !readAloud.isActive else { return }
        toggleReadAloud()
    }

    private var voiceSheet: some View {
        VoiceSettingsView(
            language: speechLanguage, preferences: readAloud.speaker.preferences, catalog: readAloud.speaker.catalog)
            .onChange(of: readAloud.speaker.preferences.voiceIdentifier(for: speechLanguage)) { _, _ in
                if isReadingAloud { readAloud.voiceChanged() }
            }
            .onDisappear { if isReadingAloud { readAloud.speedSettled() } }
    }

    /// The state of the model for the voice reading this book aloud.
    private var voiceDownload: VoiceModelStatus {
        isReadingAloud ? readAloud.voiceDownload : .none
    }

    private func apply(_ layout: SpreadLayout) {
        model.setLayout(style: style, pageSize: layout.pageSize, pagesPerSpread: layout.pagesPerSpread)
    }
}

/// How pages sit in the reading area: one page, or two side by side when the area is
/// wide and landscape, as on an iPad turned sideways.
struct SpreadLayout: Equatable {
    static let footerHeight: CGFloat = 32

    let container: CGSize
    let margin: CGFloat

    var pagesPerSpread: Int {
        container.width >= 900 && container.width > container.height ? 2 : 1
    }

    var gutter: CGFloat { margin * 2 }

    var pagerHeight: CGFloat {
        max(container.height - Self.footerHeight, 0)
    }

    var pageSize: CGSize {
        let columns = CGFloat(pagesPerSpread)
        let width = (container.width - margin * 2 - gutter * (columns - 1)) / columns
        return CGSize(width: max(width.rounded(.down), 0), height: max((pagerHeight - margin).rounded(.down), 0))
    }
}
