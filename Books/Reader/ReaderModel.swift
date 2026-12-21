import Foundation
import Observation

/// One open book: its text, how it is split into pages for the current screen, and
/// which page is showing.
@MainActor
@Observable
final class ReaderModel {
    enum State: Equatable {
        case loading
        case failed
        case ready
    }

    let bookID: String
    private(set) var state: State = .loading
    private(set) var pages: [Range<Int>] = []
    /// How many pages show at once: two side by side on a wide screen.
    private(set) var pagesPerSpread = 1
    /// Index of the spread on screen. Setting it saves the reader's place.
    var spread = 0 {
        didSet {
            guard spread != oldValue, state == .ready, !isLayingOut else { return }
            savePosition()
        }
    }

    /// The word the reader tapped, or that reading aloud or focus mode stopped on: where
    /// they start next. A UTF-16 range in the book.
    private(set) var cursor: Range<Int>?

    @ObservationIgnored private let library: LibraryStore
    /// The whole book.
    @ObservationIgnored private(set) var text = ""
    /// The book's furigana, in order of place.
    @ObservationIgnored private(set) var ruby: [RubySpan] = []
    /// The language the book is written in, as a BCP 47 code: what its source says, or
    /// else what its text looks to be. `nil` until the book has loaded, and when it
    /// cannot be told. It decides how words are found, how pages are set and which voice reads.
    private(set) var language: String?

    /// True for a book in Japanese, which is set, split into words and read in its own way.
    var isJapanese: Bool { JapaneseText.isJapanese(code: language) }
    @ObservationIgnored private var layout: Layout?
    @ObservationIgnored private var layoutTask: Task<Void, Never>?
    @ObservationIgnored private var isLayingOut = false

    private struct Layout: Equatable {
        let style: PageStyle
        let size: CGSize
        let pagesPerSpread: Int
    }

    init(bookID: String, library: LibraryStore) {
        self.bookID = bookID
        self.library = library
    }

    var spreadCount: Int {
        (pages.count + pagesPerSpread - 1) / max(pagesPerSpread, 1)
    }

    /// The page indexes shown together in a spread.
    func pageIndexes(inSpread spread: Int) -> [Int] {
        let first = spread * pagesPerSpread
        return Array(first..<min(first + pagesPerSpread, pages.count))
    }

    /// The furigana on a page, placed by offsets in the page's text. A reading whose
    /// characters run over the end of the page is left out there.
    func ruby(onPage index: Int) -> [RubySpan] {
        guard !ruby.isEmpty, pages.indices.contains(index) else { return [] }
        let page = pages[index]
        var low = 0
        var high = ruby.count
        while low < high {
            let middle = (low + high) / 2
            if ruby[middle].location < page.lowerBound { low = middle + 1 } else { high = middle }
        }
        var found: [RubySpan] = []
        while low < ruby.count, ruby[low].location < page.upperBound {
            let span = ruby[low]
            if span.location + span.length <= page.upperBound {
                found.append(RubySpan(location: span.location - page.lowerBound, length: span.length, reading: span.reading))
            }
            low += 1
        }
        return found
    }

    func text(onPage index: Int) -> String {
        guard pages.indices.contains(index) else { return "" }
        let range = pages[index]
        return (text as NSString).substring(with: NSRange(location: range.lowerBound, length: range.count))
    }

    /// The first page on screen, counting from one, for "Page 12 of 340".
    var pageNumber: Int {
        min(spread * pagesPerSpread + 1, max(pages.count, 1))
    }

    func load() async {
        guard state != .ready, let book = library.book(id: bookID) else { return }
        do {
            let content = try await library.content(for: book)
            text = content.text
            ruby = content.ruby
            language = book.language ?? StudyLanguage.code(of: content.text, near: book.position)
            state = .ready
            if let layout {
                // Through `layoutTask`, so a new layout cancels this one too.
                layoutTask?.cancel()
                let task = Task { await paginate(layout) }
                layoutTask = task
                // An unstructured task isn't cancelled with this one, so pass it on: closing the
                // reader mid-layout then stops the worker splitting the whole book.
                await withTaskCancellationHandler {
                    await task.value
                } onCancel: {
                    task.cancel()
                }
            }
        } catch {
            state = .failed
        }
    }

    /// Splits the book again for a new page size or font, keeping the reader's place.
    func setLayout(style: PageStyle, pageSize: CGSize, pagesPerSpread: Int) {
        let new = Layout(style: style, size: pageSize, pagesPerSpread: pagesPerSpread)
        guard new != layout else { return }
        layout = new
        guard state == .ready else { return }
        layoutTask?.cancel()
        layoutTask = Task { await paginate(new) }
    }

    /// The reader's place: the text offset of the first word on screen.
    var offset: Int {
        pageIndexes(inSpread: spread).first.map { pages[$0].lowerBound } ?? library.book(id: bookID)?.position ?? 0
    }

    /// Where reading aloud and focus mode begin: at the cursor while its word is on
    /// screen, otherwise at the top of the page.
    var startOffset: Int {
        cursorOnScreen?.lowerBound ?? offset
    }

    /// The text on screen, as a range in the book: the pages of the spread showing.
    var rangeOnScreen: Range<Int>? {
        let onScreen = pageIndexes(inSpread: spread)
        guard let first = onScreen.first, let last = onScreen.last else { return nil }
        return pages[first].lowerBound..<pages[last].upperBound
    }

    /// The cursor, while its word is on screen.
    var cursorOnScreen: Range<Int>? {
        guard let cursor, rangeOnScreen?.contains(cursor.lowerBound) == true else { return nil }
        return cursor
    }

    /// The page a text offset is on, counting from one, as the book is laid out now.
    func pageNumber(containing offset: Int) -> Int? {
        pages.isEmpty ? nil : Paginator.pageIndex(containing: offset, in: pages) + 1
    }

    /// The word under a point on a page, measured from the page's top-left corner, as a
    /// range in the book. A tap between words, or past the end of a line, finds the nearest
    /// word on that line. `nil` where there is no word: margins and the space between paragraphs.
    func word(at point: CGPoint, onPage index: Int) -> Range<Int>? {
        guard let layout, let offset = characterOffset(at: point, onPage: index) else { return nil }
        if layout.style.isJapanese {
            // A tap on a full stop or a closing bracket means the word it follows.
            return JapaneseText.wordRange(at: offset, in: text as NSString, preferringPrevious: true)
        }
        return FocusText.wordRange(at: offset, in: text, language: language)
    }

    /// The word to look up at a point on a page: the dictionary word under the finger,
    /// which in English can be part of what a tap marks ("listen" in "wait—listen").
    /// `nil` where there is nothing to look up, such as a dash on its own.
    func lookUp(at point: CGPoint, onPage index: Int) -> WordLookupText.Target? {
        guard let layout, let offset = characterOffset(at: point, onPage: index) else { return nil }
        return WordLookupText.target(at: offset, in: text, isJapanese: layout.style.isJapanese)
    }

    /// The offset in the book of the character under a point on a page.
    private func characterOffset(at point: CGPoint, onPage index: Int) -> Int? {
        guard let layout, pages.indices.contains(index) else { return nil }
        let character = layout.style.isJapanese
            ? GridLayout(text: text(onPage: index), ruby: ruby(onPage: index), style: layout.style, size: layout.size)
                .characterIndex(at: point)
            : PageLayout(text: text(onPage: index), style: layout.style, size: layout.size)
                .characterIndex(at: point)
        return character.map { pages[index].lowerBound + $0 }
    }

    /// The text of a word, as a term to look up in the dictionary: without the punctuation
    /// or spaces around it. `nil` when nothing is left.
    func term(in word: Range<Int>) -> String? {
        WordLookupText.term(in: word, of: text as NSString)
    }

    /// Puts the cursor on the word at a text offset, or the next word after it, shows its
    /// page and saves it as the reader's place. Past the last word there is no cursor.
    @discardableResult
    func moveCursor(to offset: Int) -> Range<Int>? {
        cursor = FocusText.wordRange(at: offset, in: text, language: language)
        // A word broken across pages starts on the page before; stay on the page tapped.
        let start = cursor?.lowerBound ?? offset
        let samePage = pages.isEmpty || Paginator.pageIndex(containing: start, in: pages) == Paginator.pageIndex(containing: offset, in: pages)
        show(offset: samePage ? start : offset)
        return cursor
    }

    /// Opens the spread that holds a text offset, and saves it as the reader's place.
    func show(offset: Int) {
        library.setPosition(offset, for: bookID)
        guard !pages.isEmpty else { return }
        isLayingOut = true
        spread = Paginator.pageIndex(containing: offset, in: pages) / max(pagesPerSpread, 1)
        isLayingOut = false
    }

    /// Turns to the spread that holds a text offset, if it is not already showing.
    /// Used while reading aloud, where the exact place is saved when reading stops.
    /// Reading only turns pages forward, so a page the reader has already turned to is not
    /// turned again, and peeking ahead is not undone.
    /// - Parameter allowingBack: True when the reader moved the place back themselves, as
    ///   with the lock screen's back button.
    func follow(offset: Int, allowingBack: Bool = false) {
        guard !pages.isEmpty else { return }
        let target = Paginator.pageIndex(containing: offset, in: pages) / max(pagesPerSpread, 1)
        if target > spread || (allowingBack && target < spread) {
            spread = target
        }
    }

    /// The part of a book-wide range that falls on a page, relative to the page's text.
    func range(_ range: Range<Int>?, onPage index: Int) -> Range<Int>? {
        guard let range, pages.indices.contains(index) else { return nil }
        let page = pages[index]
        let clamped = range.clamped(to: page)
        guard !clamped.isEmpty else { return nil }
        return (clamped.lowerBound - page.lowerBound)..<(clamped.upperBound - page.lowerBound)
    }

    func turn(by spreads: Int) {
        let target = spread + spreads
        guard target >= 0, target < spreadCount else { return }
        spread = target
    }

    private func paginate(_ layout: Layout) async {
        let text = text
        let ruby = ruby
        let worker = Task.detached(priority: .userInitiated) {
            Paginator.pages(in: text, ruby: ruby, style: layout.style, size: layout.size)
        }
        // A detached task is not cancelled with this one, so pass the cancellation on.
        let pages = await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
        guard !Task.isCancelled, layout == self.layout else { return }

        let position = library.book(id: bookID)?.position ?? 0
        isLayingOut = true
        self.pages = pages
        pagesPerSpread = layout.pagesPerSpread
        spread = Paginator.pageIndex(containing: position, in: pages) / layout.pagesPerSpread
        isLayingOut = false
    }

    private func savePosition() {
        guard let first = pageIndexes(inSpread: spread).first else { return }
        library.setPosition(pages[first].lowerBound, for: bookID)
    }
}
