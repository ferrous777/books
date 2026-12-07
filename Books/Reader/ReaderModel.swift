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

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private var text = ""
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
            text = try await library.text(for: book)
            state = .ready
            if let layout {
                await paginate(layout)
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

    func turn(by spreads: Int) {
        let target = spread + spreads
        guard target >= 0, target < spreadCount else { return }
        spread = target
    }

    private func paginate(_ layout: Layout) async {
        let text = text
        let pages = await Task.detached(priority: .userInitiated) {
            Paginator.pages(in: text, style: layout.style, size: layout.size)
        }.value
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
