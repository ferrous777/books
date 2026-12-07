import Foundation
import Testing
@testable import Books

struct BookTextTests {
    @Test func stripsGutenbergHeaderAndFooter() {
        let raw = "The Project Gutenberg eBook of Test\r\nTitle: Test\r\n\r\n*** START OF THE PROJECT GUTENBERG EBOOK TEST ***\r\n\r\nChapter 1\r\n\r\nIt begins.\r\n\r\n*** END OF THE PROJECT GUTENBERG EBOOK TEST ***\r\nLicence text"
        let text = BookText.prepared(raw, from: .gutenberg("1"))
        #expect(text == "Chapter 1\n\nIt begins.")
    }

    @Test func leavesTextWithoutMarkersWhole() {
        #expect(BookText.strippingGutenbergBoilerplate("Just a book.") == "Just a book.")
    }

    @Test func reflowJoinsWrappedLinesAndKeepsParagraphs() {
        let raw = "It is a truth\nuniversally   acknowledged,\n\n\n\nthat a single man\r\nmust be in want.\n"
        #expect(BookText.reflowed(raw) == "It is a truth universally acknowledged,\n\nthat a single man must be in want.")
        #expect(BookText.reflowed("") == "")
        #expect(BookText.reflowed("\n\n  \n") == "")
    }
}

struct CatalogTests {
    static let response = Data(#"""
    {"numFound": 4, "docs": [
      {"author_name": ["Jane Austen"], "cover_i": 14348537, "ebook_access": "public", "first_publish_year": 1813,
       "ia": ["a", "b", "c", "d"], "key": "/works/OL66554W", "title": "Pride and Prejudice",
       "id_project_gutenberg": ["1342", "42671", "45186"]},
      {"author_name": ["Seth Grahame-Smith", "Katherine Kellgren"], "ebook_access": "borrowable",
       "ia": ["zombies"], "key": "/works/OL15093171W", "title": "Pride and Prejudice and Zombies"},
      {"ebook_access": "public", "key": "/works/OL1W", "title": "No text anywhere"},
      {"ebook_access": "public", "ia": ["scan1"], "key": "/works/OL2W", "title": "Scan only"}
    ]}
    """#.utf8)

    @Test func keepsOnlyPublicBooksWithText() throws {
        let entries = try OpenLibraryCatalog.entries(fromSearchResponse: Self.response)
        #expect(entries.map(\.id) == ["OL66554W", "OL2W"])
    }

    @Test func gutenbergComesBeforeTheInternetArchive() throws {
        let entry = try #require(try OpenLibraryCatalog.entries(fromSearchResponse: Self.response).first)
        #expect(entry.title == "Pride and Prejudice")
        #expect(entry.author == "Jane Austen")
        #expect(entry.year == 1813)
        #expect(entry.sources == [
            .gutenberg("1342"), .gutenberg("42671"),
            .internetArchive("a"), .internetArchive("b"), .internetArchive("c")
        ])
    }

    @Test func sourcesPointAtTheirTextFiles() {
        #expect(TextSource.gutenberg("1342").url?.absoluteString == "https://www.gutenberg.org/cache/epub/1342/pg1342.txt")
        #expect(TextSource.internetArchive("abc").url?.absoluteString == "https://archive.org/download/abc/abc_djvu.txt")
    }

    @Test func missingAuthorAndYearAreTolerated() throws {
        let entry = try #require(try OpenLibraryCatalog.entries(fromSearchResponse: Self.response).last)
        #expect(entry.author == "")
        #expect(entry.year == nil)
        #expect(entry.coverID == nil)
    }
}

struct PaginatorTests {
    let text = StubCatalog.sampleText
    let style = PageStyle(fontSize: 18)
    let phone = CGSize(width: 340, height: 620)

    @Test func pagesRunInOrderAndCoverTheText() {
        let pages = Paginator.pages(in: text, style: style, size: phone)
        let length = text.utf16.count
        #expect(pages.count > 5)
        #expect(pages.first?.lowerBound == 0)
        #expect(pages.last?.upperBound == length)
        for (page, next) in zip(pages, pages.dropFirst()) {
            #expect(!page.isEmpty)
            #expect(page.upperBound <= next.lowerBound)
            // Only blank lines may be skipped between pages.
            let skipped = (text as NSString).substring(
                with: NSRange(location: page.upperBound, length: next.lowerBound - page.upperBound))
            let onlyBlankLines = skipped.allSatisfy { $0.isNewline }
            #expect(onlyBlankLines)
        }
    }

    @Test func aBiggerPageOrSmallerTypeMeansFewerPages() {
        let phonePages = Paginator.pages(in: text, style: style, size: phone).count
        let tabletPages = Paginator.pages(in: text, style: style, size: CGSize(width: 700, height: 900)).count
        let largeType = Paginator.pages(in: text, style: PageStyle(fontSize: 28), size: phone).count
        #expect(tabletPages < phonePages)
        #expect(largeType > phonePages)
    }

    @Test func nothingToPaginate() {
        #expect(Paginator.pages(in: "", style: style, size: phone).isEmpty)
        #expect(Paginator.pages(in: text, style: style, size: .zero).isEmpty)
        #expect(Paginator.pages(in: "\n\n\n", style: style, size: phone).isEmpty)
    }

    @Test func findsThePageHoldingAnOffset() {
        let pages = [0..<100, 102..<200, 200..<300]
        #expect(Paginator.pageIndex(containing: 0, in: pages) == 0)
        #expect(Paginator.pageIndex(containing: 99, in: pages) == 0)
        #expect(Paginator.pageIndex(containing: 101, in: pages) == 0)
        #expect(Paginator.pageIndex(containing: 102, in: pages) == 1)
        #expect(Paginator.pageIndex(containing: 250, in: pages) == 2)
        #expect(Paginator.pageIndex(containing: 9999, in: pages) == 2)
        #expect(Paginator.pageIndex(containing: 5, in: []) == 0)
    }

    @Test func aPlaceSurvivesADifferentLayout() {
        let phonePages = Paginator.pages(in: text, style: style, size: phone)
        let offset = phonePages[4].lowerBound
        let tabletPages = Paginator.pages(in: text, style: style, size: CGSize(width: 700, height: 900))
        let page = tabletPages[Paginator.pageIndex(containing: offset, in: tabletPages)]
        #expect(page.contains(offset))
    }

    @Test func spreadsAreTwoPagesOnlyWhenWideAndLandscape() {
        #expect(SpreadLayout(container: CGSize(width: 390, height: 760), margin: 24).pagesPerSpread == 1)
        #expect(SpreadLayout(container: CGSize(width: 820, height: 1100), margin: 24).pagesPerSpread == 1)
        let landscape = SpreadLayout(container: CGSize(width: 1100, height: 760), margin: 24)
        #expect(landscape.pagesPerSpread == 2)
        #expect(landscape.pageSize.width * 2 + landscape.gutter + 48 <= 1100)
        #expect(landscape.pageSize.height < 760)
    }
}

/// One simulated device: its own settings and files, sharing a sync store with others.
@MainActor
private func makeDevice(
    sync: LocalKeyValueSync, catalog: StubCatalog = StubCatalog(), clock: @escaping () -> Date = Date.init
) -> LibraryStore {
    let name = "BooksTests-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return LibraryStore(
        catalog: catalog, sync: sync, defaults: defaults,
        directory: URL.temporaryDirectory.appending(path: name), now: clock)
}

@MainActor
struct LibraryStoreTests {
    let entry = StubCatalog().entries[0]
    let other = StubCatalog().entries[1]

    @Test func addingDownloadsTheTextAndRecordsTheBook() async throws {
        let library = makeDevice(sync: LocalKeyValueSync())
        try await library.add(entry)

        let book = try #require(library.books.first)
        #expect(book.title == "Pride and Prejudice")
        #expect(book.source == .gutenberg("1342"))
        #expect(book.length == StubCatalog.sampleText.utf16.count)
        #expect(book.progress == 0)
        #expect(library.contains(entry))
        #expect(!library.contains(other))
        let libraryText = try await library.text(for: book)
        #expect(libraryText == StubCatalog.sampleText)

        try await library.add(entry)
        #expect(library.books.count == 1, "adding twice keeps one copy")
    }

    @Test func aFailedDownloadAddsNothing() async {
        let library = makeDevice(sync: LocalKeyValueSync(), catalog: StubCatalog(failsDownloads: true))
        await #expect(throws: CatalogError.textUnavailable) {
            try await library.add(entry)
        }
        #expect(library.books.isEmpty)
        #expect(library.downloading.isEmpty)
    }

    @Test func positionIsSavedAndShownAsProgress() async throws {
        let library = makeDevice(sync: LocalKeyValueSync())
        try await library.add(entry)
        let length = try #require(library.books.first).length
        library.setPosition(length / 2, for: entry.id)
        #expect(abs((library.book(id: entry.id)?.progress ?? 0) - 0.5) < 0.01)
        library.setPosition(-5, for: entry.id)
        #expect(library.book(id: entry.id)?.position == 0)
    }

    @Test func theLibrarySurvivesARelaunch() async throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let directory = URL.temporaryDirectory.appending(path: name)
        let first = LibraryStore(catalog: StubCatalog(), sync: LocalKeyValueSync(), defaults: defaults, directory: directory)
        try await first.add(entry)
        first.setPosition(1234, for: entry.id)

        let relaunched = LibraryStore(catalog: StubCatalog(failsDownloads: true), sync: LocalKeyValueSync(),
                                      defaults: defaults, directory: directory)
        let book = try #require(relaunched.books.first)
        #expect(book.position == 1234)
        let relaunchedText = try await relaunched.text(for: book)
        #expect(relaunchedText == StubCatalog.sampleText, "the text is read from disk")
        defaults.removePersistentDomain(forName: name)
    }

    @Test func aBookAndItsPlaceReachASecondDevice() async throws {
        let sync = LocalKeyValueSync()
        let phone = makeDevice(sync: sync)
        try await phone.add(entry)
        phone.setPosition(4321, for: entry.id)

        let tablet = makeDevice(sync: sync)
        let book = try #require(tablet.books.first)
        #expect(book.title == "Pride and Prejudice")
        #expect(book.position == 4321)
        let tabletText = try await tablet.text(for: book)
        #expect(tabletText == StubCatalog.sampleText, "the tablet downloads its own copy")
    }

    @Test func theLaterChangeWins() async throws {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000)
        let phone = makeDevice(sync: sync) { time }
        try await phone.add(entry)
        let tablet = makeDevice(sync: sync) { time }

        time = Date(timeIntervalSince1970: 2_000)
        tablet.setPosition(500, for: entry.id)
        time = Date(timeIntervalSince1970: 3_000)
        phone.setPosition(900, for: entry.id)

        tablet.mergeFromSync()
        phone.mergeFromSync()
        #expect(tablet.book(id: entry.id)?.position == 900)
        #expect(phone.book(id: entry.id)?.position == 900)
    }

    @Test func removingABookRemovesItEverywhere() async throws {
        let sync = LocalKeyValueSync()
        let phone = makeDevice(sync: sync)
        try await phone.add(entry)
        try await phone.add(other)
        let tablet = makeDevice(sync: sync)
        #expect(tablet.books.count == 2)

        phone.remove(try #require(phone.book(id: entry.id)))
        #expect(phone.books.map(\.id) == [other.id])
        tablet.mergeFromSync()
        #expect(tablet.books.map(\.id) == [other.id])
        #expect(tablet.book(id: entry.id) == nil)

        try await tablet.add(entry)
        phone.mergeFromSync()
        #expect(phone.contains(entry), "a removed book can be added again")
    }

    @Test func aDeviceThatWasOfflineSendsItsChangesUp() async throws {
        let sync = LocalKeyValueSync()
        let offline = makeDevice(sync: LocalKeyValueSync())
        try await offline.add(entry)
        #expect(sync.allRecords().isEmpty)

        // The same device's records, merged once the shared store is reachable.
        let online = makeDevice(sync: sync)
        #expect(online.books.isEmpty)
        try await online.add(other)
        #expect(sync.allRecords().count == 1)
    }
}

@MainActor
struct ReaderModelTests {
    @Test func opensAtTheSavedPlaceAndSavesPageTurns() async throws {
        let library = makeDevice(sync: LocalKeyValueSync())
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let style = PageStyle(fontSize: 18)
        let size = CGSize(width: 340, height: 620)
        let pages = Paginator.pages(in: StubCatalog.sampleText, style: style, size: size)
        library.setPosition(pages[3].lowerBound + 10, for: entry.id)

        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: style, pageSize: size, pagesPerSpread: 1)
        await model.load()
        #expect(model.state == .ready)
        #expect(model.pages == pages)
        #expect(model.spread == 3)
        #expect(model.pageNumber == 4)
        #expect(model.text(onPage: 0).hasPrefix("Paragraph 1."))
        #expect(library.book(id: entry.id)?.position == pages[3].lowerBound + 10, "opening does not move the place")

        model.turn(by: 1)
        #expect(model.spread == 4)
        #expect(library.book(id: entry.id)?.position == pages[4].lowerBound)

        model.turn(by: -99)
        #expect(model.spread == 4, "cannot turn past the start")
        model.spread = model.spreadCount - 1
        model.turn(by: 1)
        #expect(model.spread == model.spreadCount - 1, "cannot turn past the end")
    }

    @Test func twoPageSpreadsShowPairs() async throws {
        let library = makeDevice(sync: LocalKeyValueSync())
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 340, height: 620), pagesPerSpread: 2)
        await model.load()

        #expect(model.pageIndexes(inSpread: 0) == [0, 1])
        #expect(model.pageIndexes(inSpread: 1) == [2, 3])
        #expect(model.spreadCount == (model.pages.count + 1) / 2)
        model.turn(by: 1)
        #expect(model.pageNumber == 3)
    }

    @Test func aBookThatCannotBeDownloadedFailsToOpen() async throws {
        let sync = LocalKeyValueSync()
        let phone = makeDevice(sync: sync)
        try await phone.add(StubCatalog().entries[0])
        let tablet = makeDevice(sync: sync, catalog: StubCatalog(failsDownloads: true))

        let model = ReaderModel(bookID: StubCatalog().entries[0].id, library: tablet)
        await model.load()
        #expect(model.state == .failed)
    }
}
