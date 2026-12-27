import Foundation
import Testing
import UIKit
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

    @Test func aShortWorkIsReadableButAnErrorPageIsNot() {
        let poem = "So much depends upon a red wheel barrow glazed with rain water beside the white chickens. " +
            "That is the whole of it, and it is a poem."
        #expect(poem.count < 2000)
        #expect(BookText.isReadable(poem))
        #expect(BookText.isReadable(StubCatalog.sampleText))
        #expect(!BookText.isReadable(""))
        #expect(!BookText.isReadable("Item not available"), "an empty scan")
        let page = "<!DOCTYPE html> <html><body>" + String(repeating: "The item you asked for could not be found. ", count: 20)
        #expect(!BookText.isReadable(page))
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

    @Test func stopsWhenItsTaskIsCancelled() async {
        let (text, style, phone) = (text, style, phone)
        let pages = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return Paginator.pages(in: text, style: style, size: phone)
        }.value
        #expect(pages.isEmpty, "a cancelled layout does not go through the whole book")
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

/// Something for a download to wait on, so a test can act while it is under way.
@MainActor
private final class DownloadHook {
    var run: () async -> Void = {}
    func fire() async { await run() }
}

/// A catalog whose text differs by source, as editions do.
private struct EditionCatalog: BookCatalog {
    var hook: DownloadHook?

    static func text(of source: TextSource) -> String {
        "This is the text of the edition that came from \(source.name)."
    }

    func search(_ query: CatalogQuery) async throws -> CatalogPage { CatalogPage(entries: [], total: 0) }

    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource) {
        guard let source = sources.first else { throw CatalogError.textUnavailable }
        await hook?.fire()
        return (Self.text(of: source), source)
    }
}

/// One simulated device: its own settings and files, sharing a sync store with others.
@MainActor
private func makeDevice(
    sync: LocalKeyValueSync, catalog: any BookCatalog = StubCatalog(), clock: @escaping () -> Date = Date.init,
    defaults given: UserDefaults? = nil
) -> LibraryStore {
    let name = "BooksTests-\(UUID().uuidString)"
    let defaults = given ?? UserDefaults(suiteName: name)!
    if given == nil { defaults.removePersistentDomain(forName: name) }
    return LibraryStore(
        catalog: catalog, sync: sync, defaults: defaults,
        directory: URL.temporaryDirectory.appending(path: name), now: clock)
}

@MainActor
struct SyncLimitTests {
    let entry = StubCatalog().entries[0]
    let other = StubCatalog().entries[1]

    @Test func oldRemovalsAreForgottenEverywhere() async throws {
        let sync = LocalKeyValueSync()
        var date = Date(timeIntervalSince1970: 1_000_000_000)
        let phone = makeDevice(sync: sync, clock: { date })
        try await phone.add(entry)
        try await phone.add(other)
        phone.remove(try #require(phone.book(id: entry.id)))
        #expect(sync.allRecords().count == 2, "a recent removal is kept so it can sync")

        date += LibraryStore.deletionRetention + 60
        #expect(phone.pruneDeletions())
        #expect(phone.records[entry.id] == nil)
        #expect(phone.records[other.id] != nil, "books still in the library stay")
        #expect(sync.allRecords().keys.sorted() == ["book.\(other.id)"])
        #expect(!phone.pruneDeletions(), "nothing left to prune")
    }

    @Test func aDeviceClearsExpiredRemovalsItNeverSaw() async throws {
        let sync = LocalKeyValueSync()
        var date = Date(timeIntervalSince1970: 1_000_000_000)
        let phone = makeDevice(sync: sync, clock: { date })
        try await phone.add(entry)
        phone.remove(try #require(phone.book(id: entry.id)))

        date += LibraryStore.deletionRetention + 60
        let tablet = makeDevice(sync: sync, clock: { date })
        #expect(tablet.records.isEmpty)
        #expect(sync.allRecords().isEmpty)
    }

    @Test func aFullStoreTakesANewBookOnceOldRemovalsArePruned() async throws {
        let sync = LocalKeyValueSync(capacity: 1)
        var date = Date(timeIntervalSince1970: 1_000_000_000)
        let phone = makeDevice(sync: sync, clock: { date })
        try await phone.add(entry)
        phone.remove(try #require(phone.book(id: entry.id)))
        try await phone.add(other)
        #expect(phone.syncIsFull, "the removal record fills the store")
        #expect(sync.allRecords()["book.\(other.id)"] == nil)

        date += LibraryStore.deletionRetention + 60
        phone.mergeFromSync()
        #expect(sync.allRecords().keys.sorted() == ["book.\(other.id)"], "pruned, then uploaded, in one merge")
        #expect(!phone.syncIsFull, "the warning clears once everything fits")
    }

    @Test func aFullStoreAtLaunchIsReported() async throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let first = makeDevice(sync: LocalKeyValueSync(), defaults: defaults)
        try await first.add(entry)

        // Next launch, with an iCloud store that is already full: the first merge's upload
        // is refused, and the library must hear about it.
        let full = LocalKeyValueSync(capacity: 0)
        let relaunched = makeDevice(sync: full, defaults: defaults)
        #expect(relaunched.book(id: entry.id) != nil)
        #expect(relaunched.syncIsFull)
        defaults.removePersistentDomain(forName: name)
    }

    @Test func aFullStoreIsReported() {
        let sync = LocalKeyValueSync()
        let library = makeDevice(sync: sync)
        #expect(!library.syncIsFull)
        sync.onQuotaExceeded?()
        #expect(library.syncIsFull)
        // Another device's change arrives: nothing was freed or retried, so the warning stays.
        sync.onExternalChange?()
        #expect(library.syncIsFull)
    }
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

    @Test func aBookSyncedInDuringItsDownloadKeepsItsPlace() async throws {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000)
        let hook = DownloadHook()
        let tablet = makeDevice(sync: sync) { time }
        let phone = makeDevice(sync: sync, catalog: EditionCatalog(hook: hook)) { time }
        // While the phone downloads, the tablet adds the same book and reads some of it.
        hook.run = {
            try? await tablet.add(entry)
            time = Date(timeIntervalSince1970: 2_000)
            tablet.setPosition(500, for: entry.id)
            phone.mergeFromSync()
            time = Date(timeIntervalSince1970: 3_000)
        }

        try await phone.add(entry)
        #expect(phone.book(id: entry.id)?.position == 500)
        #expect(phone.downloading.isEmpty)
        tablet.mergeFromSync()
        #expect(tablet.book(id: entry.id)?.position == 500, "the place is not reset on other devices")
    }

    @Test func aChangeOfSourceDropsTheSavedText() async throws {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000)
        let phone = makeDevice(sync: sync, catalog: EditionCatalog()) { time }
        try await phone.add(entry)
        let first = try #require(phone.book(id: entry.id))
        #expect(try await phone.text(for: first) == EditionCatalog.text(of: .gutenberg("1342")))

        // Another device removes the book and adds it again from a different source. The
        // phone was offline for the removal and sees only the final record.
        let tablet = makeDevice(sync: sync, catalog: EditionCatalog()) { time }
        time = Date(timeIntervalSince1970: 2_000)
        tablet.remove(try #require(tablet.book(id: entry.id)))
        time = Date(timeIntervalSince1970: 3_000)
        try await tablet.add(CatalogEntry(
            id: entry.id, title: entry.title, author: entry.author, year: entry.year, coverID: nil,
            sources: [.internetArchive("scan")]))
        tablet.setPosition(40, for: entry.id)

        phone.mergeFromSync()
        let second = try #require(phone.book(id: entry.id))
        #expect(second.source == .internetArchive("scan"))
        #expect(second.position == 40)
        #expect(try await phone.text(for: second) == EditionCatalog.text(of: .internetArchive("scan")))
    }

    @Test func aDownloadForAnOlderSourceIsNotSaved() async throws {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000)
        let phone = makeDevice(sync: sync, catalog: EditionCatalog()) { time }
        try await phone.add(entry)
        let old = try #require(phone.book(id: entry.id))

        // Another device moves the book to another edition, and the phone takes that in while a
        // reader still holds the old record.
        let tablet = makeDevice(sync: sync, catalog: EditionCatalog()) { time }
        time = Date(timeIntervalSince1970: 2_000)
        tablet.remove(try #require(tablet.book(id: entry.id)))
        time = Date(timeIntervalSince1970: 3_000)
        try await tablet.add(CatalogEntry(
            id: entry.id, title: entry.title, author: entry.author, year: entry.year, coverID: nil,
            sources: [.internetArchive("scan")]))
        phone.mergeFromSync()

        await #expect(throws: CancellationError.self) { try await phone.text(for: old) }
        let current = try #require(phone.book(id: entry.id))
        #expect(try await phone.text(for: current) == EditionCatalog.text(of: .internetArchive("scan")))
    }

    @Test func theSelectedBookIsPreferredToTheMostRecent() async throws {
        var time = Date(timeIntervalSince1970: 1_000)
        let library = makeDevice(sync: LocalKeyValueSync()) { time }
        #expect(library.book(preferring: nil) == nil)
        try await library.add(entry)
        time = Date(timeIntervalSince1970: 2_000)
        try await library.add(other)

        #expect(library.books.first?.id == other.id)
        #expect(library.book(preferring: entry.id)?.id == entry.id, "the book open in the window, not the newest")
        #expect(library.book(preferring: nil)?.id == other.id)
        #expect(library.book(preferring: "gone")?.id == other.id)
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

    @Test func aWordIsLookedUpWithoutItsPunctuation() async throws {
        let library = makeDevice(sync: LocalKeyValueSync())
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 340, height: 620), pagesPerSpread: 1)
        await model.load()

        // The sample text starts "Paragraph 1."
        let word = try #require(model.moveCursor(to: 0))
        #expect(model.term(in: word) == "Paragraph")
        #expect(model.term(in: 0..<("Paragraph 1." as NSString).length) == "Paragraph 1")
        #expect(model.term(in: 9..<10) == nil, "a space alone is no term")
        #expect(model.term(in: 0..<Int.max) != nil, "a range past the end is clamped")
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

/// The privacy manifest ships in the app and declares what the App Store needs.
struct PrivacyManifestTests {
    @Test func theAppCarriesItsPrivacyManifest() throws {
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"), "PrivacyInfo.xcprivacy is in the app")
        let manifest = try #require(
            try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as? [String: Any])
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect(manifest["NSPrivacyTrackingDomains"] == nil, "an empty list can be rejected (ITMS-91064)")
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)
        let apis = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        // UserDefaults is the only API in the app's own code that needs a reason.
        #expect(apis.count == 1)
        let defaults = try #require(apis.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategoryUserDefaults" },
                                    "UserDefaults holds the library and settings, so its reason is declared")
        // Its own defaults, and the app group's, which its widget reads the reading figures from.
        #expect(defaults["NSPrivacyAccessedAPITypeReasons"] as? [String] == ["CA92.1", "1C8F.1"])
    }

    @Test func theWidgetCarriesItsOwnManifestAndSharesTheAppsGroup() throws {
        let widget = try #require(Bundle.main.builtInPlugInsURL?.appending(path: "BooksWidget.appex"))
        let manifest = try #require(
            try PropertyListSerialization.propertyList(
                from: Data(contentsOf: widget.appending(path: "PrivacyInfo.xcprivacy")), format: nil) as? [String: Any])
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)
        let apis = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        #expect(apis.map { $0["NSPrivacyAccessedAPITypeReasons"] as? [String] } == [["1C8F.1"]])

        let info = try #require(
            try PropertyListSerialization.propertyList(
                from: Data(contentsOf: widget.appending(path: "Info.plist")), format: nil) as? [String: Any])
        #expect((info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension")
        let appID = try #require(Bundle.main.bundleIdentifier)
        #expect((info["CFBundleIdentifier"] as? String)?.hasPrefix(appID + ".") == true, "an extension's id starts with its app's")
        #expect(info["CFBundleShortVersionString"] as? String == Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String)
        #expect(ReadingSnapshot.appGroup == "group." + appID)
    }
}

/// The launch screen has the paper colour, so the app never flashes white, and About says
/// which version this is and carries the licences of what the app is built with.
@MainActor
struct LaunchAndAboutTests {
    @Test func theLaunchScreenIsPaperInLightAndDark() throws {
        let launch = try #require(Bundle.main.object(forInfoDictionaryKey: "UILaunchScreen") as? [String: Any])
        let name = try #require(launch["UIColorName"] as? String)
        let color = try #require(UIColor(named: name), "the launch colour \(name) is in the app's asset catalogue")
        func brightness(_ style: UIUserInterfaceStyle) -> CGFloat {
            var white: CGFloat = 0
            color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getWhite(&white, alpha: nil)
            return white
        }
        // Cream paper in light mode, dark paper in dark mode: never white, never black.
        #expect((0.85..<1).contains(brightness(.light)))
        #expect((0.05..<0.2).contains(brightness(.dark)))
    }

    @Test func aboutShowsTheVersionAndBuild() {
        #expect(CreditsView.versionLine(info: ["CFBundleName": "Books", "CFBundleShortVersionString": "1.2", "CFBundleVersion": "34"]) == "Books 1.2 (34)")
        #expect(CreditsView.versionLine(info: ["CFBundleName": "Books", "CFBundleShortVersionString": "1.2"]) == "Books 1.2")
        #expect(CreditsView.versionLine(info: [:]) == "Books")
        #expect(CreditsView.versionLine().contains("("))
    }

    @Test func theLicencesOfWhatTheAppIsBuiltWithAreInTheAppToReadOffline() throws {
        let licenses = BundledLicense.all()
        #expect(Set(licenses.map(\.name)).isSuperset(of: ["Kokoro-82M", "kokoro-ios", "MLX Swift", "MLXUtilsLibrary", "MisakiSwift", "swift-numerics", "Unicode Han Database", "ZIPFoundation"]))
        // The Kokoro inference code SpeechKit vendors is MIT, separate from the model's weights.
        let inference = try #require(licenses.first { $0.name == "kokoro-ios" }).text
        #expect(inference.contains("MIT License") && inference.contains("Copyright (c) 2025 Lassi Maksimainen") && inference.contains("Permission is hereby granted"))
        // MIT asks for the copyright and permission notice; Apache 2.0 for a copy of the licence.
        let mlx = try #require(licenses.first { $0.name == "MLX Swift" }).text
        #expect(mlx.contains("MIT License") && mlx.contains("Copyright (c) 2023 ml-explore") && mlx.contains("Permission is hereby granted"))
        let kokoro = try #require(licenses.first { $0.name == "Kokoro-82M" }).text
        #expect(kokoro.contains("Kokoro-82M") && kokoro.contains("downloaded by SpeechKit") && !kokoro.contains("bundled with the app") && kokoro.contains("Version 2.0, January 2004") && kokoro.contains("END OF TERMS AND CONDITIONS"))
        for license in licenses {
            #expect(license.text.count > 500, "\(license.name) has its full text")
        }
    }
}
