import Foundation
import Testing
@testable import Books

/// One simulated device's marks: its own settings, sharing a sync store with others.
@MainActor
private func makeMarks(
    sync: LocalKeyValueSync, clock: @escaping () -> Date = Date.init, defaults given: UserDefaults? = nil
) -> MarkStore {
    let name = "BooksTests-\(UUID().uuidString)"
    let defaults = given ?? UserDefaults(suiteName: name)!
    if given == nil { defaults.removePersistentDomain(forName: name) }
    return MarkStore(sync: sync, defaults: defaults, now: clock)
}

@MainActor
struct MarkTextTests {
    static let text = "It was the best of times. It was the worst of times.\n\nMr. Darcy bowed. “Stop!” he cried.\n\nThe end."

    func sentence(at word: String, in text: String = text, language: String? = "en") -> String? {
        let offset = (text as NSString).range(of: word).location
        return MarkText.sentence(at: offset, in: text, language: language)
            .map { (text as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
    }

    @Test func aHighlightCoversTheSentenceHoldingTheWord() {
        #expect(sentence(at: "best") == "It was the best of times.")
        #expect(sentence(at: "worst") == "It was the worst of times.")
        #expect(sentence(at: "Darcy") == "Mr. Darcy bowed.", "a title does not end the sentence")
        #expect(sentence(at: "cried") == "“Stop!” he cried.")
        #expect(sentence(at: "end") == "The end.")
    }

    @Test func thereIsNoSentenceBetweenParagraphsOrPastTheEnd() {
        let gap = (Self.text as NSString).range(of: "\n\n").location
        #expect(MarkText.sentence(at: gap, in: Self.text, language: "en") == nil)
        #expect(MarkText.sentence(at: Self.text.utf16.count, in: Self.text, language: "en") == nil)
        #expect(MarkText.sentence(at: -1, in: Self.text, language: "en") == nil)
        #expect(MarkText.sentence(at: 0, in: "", language: "en") == nil)
    }

    @Test func aJapaneseHighlightCoversItsSentence() {
        let text = "吾輩は猫である。名前はまだ無い。\n\nどこで生れたかとんと見当がつかぬ。"
        #expect(sentence(at: "名前", in: text, language: "ja") == "名前はまだ無い。")
        #expect(sentence(at: "見当", in: text, language: "ja") == "どこで生れたかとんと見当がつかぬ。")
    }

    @Test func aRowQuotesTheMarkedWords() {
        let date = Date(timeIntervalSince1970: 0)
        let range = MarkText.sentence(at: 30, in: Self.text, language: "en")!
        let highlight = Mark(id: "a", bookID: "b", kind: .highlight, start: range.lowerBound, length: range.count, createdAt: date, updatedAt: date)
        #expect(MarkText.excerpt(for: highlight, in: Self.text) == "It was the worst of times.")

        // A bookmark quotes what follows it, on one line, cut short.
        let bookmark = Mark(id: "c", bookID: "b", kind: .bookmark, start: 26, length: 0, createdAt: date, updatedAt: date)
        #expect(MarkText.excerpt(for: bookmark, in: Self.text) == "It was the worst of times. Mr. Darcy bowed. “Stop!” he cried. The end.")
        let long = String(repeating: "word ", count: 100)
        let quoted = MarkText.excerpt(for: Mark(id: "d", bookID: "b", kind: .bookmark, start: 0, length: 0, createdAt: date, updatedAt: date), in: long)
        #expect(quoted.hasSuffix("…"))
        #expect(quoted.count <= MarkText.excerptLength + 1)

        // A mark past the end of a text that has changed quotes nothing, and does not crash.
        let stray = Mark(id: "e", bookID: "b", kind: .highlight, start: 5_000, length: 20, createdAt: date, updatedAt: date)
        #expect(MarkText.excerpt(for: stray, in: Self.text) == "")
    }

    @Test func aNoteIsTrimmedAndKeptWithinItsLimit() {
        #expect(Mark.cleaned(note: "  a thought \n") == "a thought")
        #expect(Mark.cleaned(note: " \n ") == nil)
        #expect(Mark.cleaned(note: nil) == nil)
        #expect(Mark.cleaned(note: String(repeating: "x", count: 5_000))?.count == Mark.noteLimit)
    }
}

@MainActor
struct MarkStoreTests {
    let book = "OL66554W"

    @Test func highlightsAndBookmarksAreKeptInTextOrder() {
        let marks = makeMarks(sync: LocalKeyValueSync())
        marks.highlight(200..<240, in: book)
        marks.addBookmark(at: 100, in: book)
        marks.highlight(10..<40, in: book)

        #expect(marks.marks(in: book).map(\.start) == [10, 100, 200])
        #expect(marks.highlights(in: book).map(\.range) == [10..<40, 200..<240])
        #expect(marks.bookmarks(in: book).map(\.start) == [100])
        #expect(marks.marks(in: "another").isEmpty)
        #expect(marks.highlight(at: 25, in: book)?.range == 10..<40)
        #expect(marks.highlight(at: 40, in: book) == nil)
    }

    @Test func highlightingTheSamePassageTwiceKeepsOne() throws {
        let marks = makeMarks(sync: LocalKeyValueSync())
        let first = try #require(marks.highlight(10..<40, in: book))
        marks.setNote("mine", for: first)
        let again = try #require(marks.highlight(10..<40, in: book))
        #expect(again.id == first.id)
        #expect(again.note == "mine")
        #expect(marks.highlight(15..<20, in: book)?.id == first.id, "a part of one is already highlighted")
        #expect(marks.highlights(in: book).count == 1)
        #expect(marks.highlight(5..<5, in: book) == nil, "nothing to highlight")
    }

    @Test func overlappingHighlightsBecomeOneAndKeepTheNote() throws {
        let marks = makeMarks(sync: LocalKeyValueSync())
        let first = try #require(marks.highlight(10..<40, in: book))
        marks.setNote("kept", for: first)
        marks.highlight(60..<80, in: book)
        let joined = try #require(marks.highlight(30..<70, in: book))
        #expect(marks.highlights(in: book).map(\.range) == [10..<80])
        #expect(joined.note == "kept")
        // Side by side is not overlapping.
        marks.highlight(80..<90, in: book)
        #expect(marks.highlights(in: book).map(\.range) == [10..<80, 80..<90])
    }

    @Test func aBookmarkBelongsToThePagesThatShowItsPlace() {
        let marks = makeMarks(sync: LocalKeyValueSync())
        let mark = marks.addBookmark(at: 1_000, in: book)
        #expect(marks.bookmarks(in: 1_000..<1_800, of: book) == [mark])
        #expect(marks.bookmarks(in: 0..<1_000, of: book).isEmpty)
        // A bigger page shows the same place part-way down: it is still that page's bookmark.
        #expect(marks.bookmarks(in: 600..<2_000, of: book) == [mark])
        #expect(marks.addBookmark(at: 1_000, in: book).id == mark.id, "the same place is bookmarked once")
        #expect(marks.addBookmark(at: -5, in: book).start == 0)

        marks.remove(mark)
        #expect(marks.bookmarks(in: 600..<2_000, of: book).isEmpty)
        #expect(marks.bookmarks(in: book).map(\.start) == [0])
    }

    /// Two pages bookmarked on a phone can share a spread on a tablet. Removing one there
    /// leaves the other, on both devices.
    @Test func removingOneOfTwoBookmarksOnASpreadKeepsTheOther() throws {
        let sync = LocalKeyValueSync()
        let phone = makeMarks(sync: sync)
        let first = phone.addBookmark(at: 1_000, in: book)
        let second = phone.addBookmark(at: 1_900, in: book)
        let tablet = makeMarks(sync: sync)
        let onSpread = tablet.bookmarks(in: 800..<2_600, of: book)
        #expect(onSpread.map(\.id) == [first.id, second.id])

        tablet.remove(try #require(onSpread.first))
        phone.mergeFromSync()
        #expect(tablet.bookmarks(in: book).map(\.id) == [second.id])
        #expect(phone.bookmarks(in: book).map(\.id) == [second.id])
    }

    @Test func notesAreWrittenChangedAndRemoved() throws {
        let marks = makeMarks(sync: LocalKeyValueSync())
        let mark = try #require(marks.highlight(10..<40, in: book))
        marks.setNote("  First thought.  ", for: mark)
        #expect(marks.highlights(in: book).first?.note == "First thought.")
        marks.setNote("Second thought.", for: mark)
        #expect(marks.highlights(in: book).first?.note == "Second thought.")
        marks.setNote("   ", for: mark)
        #expect(marks.highlights(in: book).first?.note == nil)
        #expect(marks.highlights(in: book).count == 1, "the highlight stays")

        // A bookmark takes no note.
        let bookmark = marks.addBookmark(at: 0, in: book)
        #expect(!marks.setNote("no", for: bookmark))
        #expect(marks.bookmarks(in: book).first?.note == nil)
    }

    @Test func marksSurviveARelaunch() throws {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let marks = makeMarks(sync: LocalKeyValueSync(), defaults: defaults)
        let mark = try #require(marks.highlight(10..<40, in: book))
        marks.setNote("still here", for: mark)

        // A fresh sync store too, as when iCloud is signed out: the device's own copy is enough.
        let relaunched = makeMarks(sync: LocalKeyValueSync(), defaults: defaults)
        #expect(relaunched.highlights(in: book).map(\.note) == ["still here"])
    }

    @Test func marksReachASecondDeviceByPlaceInTheText() throws {
        let sync = LocalKeyValueSync()
        let phone = makeMarks(sync: sync)
        let mark = try #require(phone.highlight(4_321..<4_400, in: book))
        phone.setNote("from the phone", for: mark)
        phone.addBookmark(at: 9_000, in: book)

        let tablet = makeMarks(sync: sync)
        #expect(tablet.highlights(in: book).map(\.range) == [4_321..<4_400])
        #expect(tablet.highlights(in: book).first?.note == "from the phone")
        #expect(tablet.bookmarks(in: book).map(\.start) == [9_000])
        #expect(sync.allRecords().keys.filter { $0.hasPrefix("marks.") }.count == 1, "one record for the book")
    }

    @Test func marksMadeOnTwoDevicesAtOnceAreAllKept() {
        let sync = LocalKeyValueSync()
        let phone = makeMarks(sync: sync)
        let tablet = makeMarks(sync: sync)
        // Neither has heard of the other's mark when it makes its own.
        phone.highlight(10..<40, in: book)
        tablet.highlight(500..<540, in: book)
        #expect(tablet.highlights(in: book).map(\.start) == [10, 500], "writing takes in what is in the store")
        #expect(phone.highlights(in: book).map(\.start) == [10])
        phone.mergeFromSync()
        #expect(phone.highlights(in: book).map(\.start) == [10, 500])
    }

    @Test func theLaterChangeToAMarkWins() throws {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000)
        let phone = makeMarks(sync: sync, clock: { time })
        let mark = try #require(phone.highlight(10..<40, in: book))
        let tablet = makeMarks(sync: sync, clock: { time })

        time = Date(timeIntervalSince1970: 2_000)
        tablet.setNote("tablet", for: mark)
        time = Date(timeIntervalSince1970: 3_000)
        phone.setNote("phone, later", for: mark)
        tablet.mergeFromSync()
        #expect(tablet.highlights(in: book).first?.note == "phone, later")
        #expect(phone.highlights(in: book).first?.note == "phone, later")
    }

    @Test func aDeviceThatWasOfflineSendsItsMarksUp() throws {
        let sync = LocalKeyValueSync()
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        // Marked with no account: nothing reaches the shared store.
        let offline = makeMarks(sync: LocalKeyValueSync(), defaults: defaults)
        offline.highlight(10..<40, in: book)
        #expect(sync.allRecords().isEmpty)

        // Signed in: the next launch sends them up.
        _ = makeMarks(sync: sync, defaults: defaults)
        #expect(makeMarks(sync: sync).highlights(in: book).map(\.start) == [10])
    }

    @Test func removingAMarkRemovesItEverywhereAndForgetsTheNote() throws {
        let sync = LocalKeyValueSync()
        let phone = makeMarks(sync: sync)
        let mark = try #require(phone.highlight(10..<40, in: book))
        phone.setNote("private", for: mark)
        let tablet = makeMarks(sync: sync)
        #expect(tablet.highlights(in: book).count == 1)

        phone.remove(mark)
        tablet.mergeFromSync()
        #expect(tablet.marks(in: book).isEmpty)
        #expect(phone.marks(in: book).isEmpty)
        let stored = try #require(sync.allRecords()["marks.\(book)"])
        #expect(String(decoding: stored, as: UTF8.self).contains("private") == false, "what was written does not outlive the mark")
    }

    @Test func removingABookRemovesItsMarks() {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000)
        let phone = makeMarks(sync: sync, clock: { time })
        phone.highlight(10..<40, in: book)
        phone.addBookmark(at: 0, in: book)
        phone.highlight(10..<40, in: "other")
        let tablet = makeMarks(sync: sync, clock: { time })

        time = Date(timeIntervalSince1970: 2_000)
        phone.removeAll(in: book)
        tablet.mergeFromSync()
        #expect(phone.marks(in: book).isEmpty)
        #expect(tablet.marks(in: book).isEmpty)
        #expect(tablet.marks(in: "other").count == 1)
    }

    /// The tablet's note had not reached the phone when the phone removed the book. It is
    /// removed all the same, and does not come back when the book is added again.
    @Test func removingABookRemovesMarksThisDeviceHadNotHeardOf() throws {
        let shared = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000)
        // The phone is out of touch: it has a store of its own until it catches up.
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let offlinePhone = makeMarks(sync: LocalKeyValueSync(), clock: { time }, defaults: defaults)
        let tablet = makeMarks(sync: shared, clock: { time })
        let mark = try #require(tablet.highlight(10..<40, in: book))
        tablet.setNote("written on the tablet", for: mark)

        time = Date(timeIntervalSince1970: 2_000)
        offlinePhone.removeAll(in: book)
        #expect(offlinePhone.cleared[book] == time, "recorded though the phone had no marks to remove")

        // Back in touch: the removal reaches the store, and the note does not reach the phone.
        let phone = makeMarks(sync: shared, clock: { time }, defaults: defaults)
        #expect(phone.marks(in: book).isEmpty)
        let stored = try #require(shared.allRecords()["marks.\(book)"])
        #expect(!String(decoding: stored, as: UTF8.self).contains("written on the tablet"), "the note is gone from the store")
        tablet.mergeFromSync()
        #expect(tablet.marks(in: book).isEmpty)

        // The book is added again: only marks made since survive, everywhere.
        time = Date(timeIntervalSince1970: 3_000)
        phone.highlight(50..<60, in: book)
        tablet.mergeFromSync()
        #expect(phone.highlights(in: book).map(\.range) == [50..<60])
        #expect(tablet.highlights(in: book).map(\.range) == [50..<60])
        #expect(makeMarks(sync: shared, clock: { time }).highlights(in: book).map(\.range) == [50..<60])
    }

    /// A mark changed on another device after the book was removed here is a mark in the
    /// book added back, and is kept.
    @Test func aMarkMadeAfterTheBookWasRemovedIsKept() {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000)
        let phone = makeMarks(sync: sync, clock: { time })
        let tablet = makeMarks(sync: sync, clock: { time })
        phone.highlight(10..<40, in: book)
        time = Date(timeIntervalSince1970: 2_000)
        phone.removeAll(in: book)
        time = Date(timeIntervalSince1970: 3_000)
        tablet.highlight(70..<90, in: book)
        phone.mergeFromSync()
        #expect(tablet.highlights(in: book).map(\.range) == [70..<90])
        #expect(phone.highlights(in: book).map(\.range) == [70..<90])
    }

    /// The note editor is told when its highlight has gone, so the draft is not lost unseen.
    @Test func savingANoteOnAHighlightRemovedElsewhereSaysSo() throws {
        let sync = LocalKeyValueSync()
        let phone = makeMarks(sync: sync)
        let mark = try #require(phone.highlight(10..<40, in: book))
        let tablet = makeMarks(sync: sync)
        // The phone's editor is open on the highlight when the tablet removes it.
        tablet.remove(mark)
        phone.mergeFromSync()
        #expect(phone.current(mark) == nil)
        #expect(!phone.setNote("a draft", for: mark), "nothing was saved, and the editor is told")
        #expect(phone.marks(in: book).isEmpty)
        // An ordinary save says it worked, as does one that changes nothing.
        let other = try #require(phone.highlight(50..<60, in: book))
        #expect(phone.setNote("kept", for: other))
        #expect(phone.setNote("kept", for: other))
        #expect(phone.current(other)?.note == "kept")
    }

    @Test func oldRemovalsAreForgottenEverywhere() throws {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000_000)
        let phone = makeMarks(sync: sync, clock: { time })
        let mark = try #require(phone.highlight(10..<40, in: book))
        phone.highlight(100..<140, in: "other")
        phone.remove(mark)
        #expect(phone.records[book]?.count == 1, "the removal is kept, to sync")

        time = time.addingTimeInterval(LibraryStore.deletionRetention + 60)
        phone.mergeFromSync()
        #expect(phone.records[book] == nil)
        #expect(sync.allRecords()["marks.\(book)"] == nil, "and its record is cleared from the store")
        #expect(sync.allRecords()["marks.other"] != nil)

        // A device that never saw the removal does not bring the mark back.
        let tablet = makeMarks(sync: sync, clock: { time })
        #expect(tablet.marks(in: book).isEmpty)
    }

    @Test func anOldClearingIsForgottenToo() {
        let sync = LocalKeyValueSync()
        var time = Date(timeIntervalSince1970: 1_000_000)
        let phone = makeMarks(sync: sync, clock: { time })
        phone.highlight(10..<40, in: book)
        phone.removeAll(in: book)
        #expect(sync.allRecords()["marks.\(book)"] != nil, "the clearing is kept, to sync")
        #expect(phone.records[book] == nil, "with no marks under it")

        time = time.addingTimeInterval(LibraryStore.deletionRetention + 60)
        phone.mergeFromSync()
        #expect(phone.cleared.isEmpty)
        #expect(sync.allRecords().isEmpty)
    }

    @Test func aFullStoreIsReportedAndMarksStayOnTheDevice() throws {
        let sync = LocalKeyValueSync(capacity: 1)
        let marks = makeMarks(sync: sync)
        marks.highlight(10..<40, in: book)
        #expect(!marks.syncIsFull)
        marks.highlight(10..<40, in: "second")
        #expect(marks.syncIsFull)
        #expect(marks.highlights(in: "second").count == 1, "the mark is kept here all the same")

        // A change to a book the store already holds still goes up.
        marks.highlight(100..<140, in: book)
        let sent = try #require(sync.allRecords()["marks.\(book)"])
        #expect(try JSONDecoder().decode(MarkStore.BookRecord.self, from: sent).marks.count == 2)
        // Merging tries the refused book again, and is refused again.
        marks.mergeFromSync()
        #expect(marks.syncIsFull)
        #expect(sync.allRecords().count == 1)
    }

    @Test func theLibrarysRecordsAreLeftAlone() async throws {
        let sync = LocalKeyValueSync()
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        defer { defaults.removePersistentDomain(forName: name) }
        let library = LibraryStore(
            catalog: StubCatalog(), sync: sync, defaults: defaults, directory: URL.temporaryDirectory.appending(path: name))
        let entry = StubCatalog().entries[0]
        try await library.add(entry)

        // Both keep their records in the one store, under their own prefixes.
        let marks = makeMarks(sync: sync)
        marks.highlight(10..<40, in: entry.id)
        library.mergeFromSync()
        library.pruneDeletions()
        marks.mergeFromSync()
        #expect(library.books.map(\.id) == [entry.id])
        #expect(marks.highlights(in: entry.id).count == 1)
        #expect(Set(sync.allRecords().keys) == ["book.\(entry.id)", "marks.\(entry.id)"])
    }
}

/// Marks in the reader: by place in the text, so they move with the layout.
@MainActor
struct ReaderMarkTests {
    func openBook(size: CGSize = CGSize(width: 340, height: 620), pagesPerSpread: Int = 1) async throws -> (ReaderModel, LibraryStore) {
        let name = "BooksTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let library = LibraryStore(
            catalog: StubCatalog(), sync: LocalKeyValueSync(), defaults: defaults,
            directory: URL.temporaryDirectory.appending(path: name))
        let entry = StubCatalog().entries[0]
        try await library.add(entry)
        let model = ReaderModel(bookID: entry.id, library: library)
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: size, pagesPerSpread: pagesPerSpread)
        await model.load()
        try #require(model.pages.count > 4)
        return (model, library)
    }

    @Test func aBookmarkStaysOnItsWordsWhenThePagesChange() async throws {
        let (model, _) = try await openBook()
        let marks = makeMarks(sync: LocalKeyValueSync())
        model.turn(by: 3)
        let screen = try #require(model.rangeOnScreen)
        #expect(screen == model.pages[3])
        marks.addBookmark(at: screen.lowerBound, in: model.bookID)
        #expect(model.pageNumber(containing: screen.lowerBound) == 4)

        // Bigger pages, two at a time: the bookmark is on whichever spread holds its words.
        model.setLayout(style: PageStyle(fontSize: 18), pageSize: CGSize(width: 500, height: 900), pagesPerSpread: 2)
        for _ in 0..<200 where model.pagesPerSpread != 2 { await Task.yield() }
        try #require(model.pagesPerSpread == 2)
        let now = try #require(model.rangeOnScreen)
        #expect(now.contains(screen.lowerBound), "the reader's place moved with the layout")
        #expect(marks.bookmarks(in: now, of: model.bookID).count == 1)
        #expect(model.pageNumber(containing: screen.lowerBound) != 4)
        model.turn(by: 1)
        #expect(marks.bookmarks(in: try #require(model.rangeOnScreen), of: model.bookID).isEmpty)
    }

    @Test func aHighlightIsDrawnOnEachPageItRunsOver() async throws {
        let (model, _) = try await openBook()
        let marks = makeMarks(sync: LocalKeyValueSync())
        // From three characters before the end of the first page to five into the second.
        let edge = model.pages[0].upperBound
        marks.highlight((edge - 3)..<(edge + 5), in: model.bookID)
        let onPage = { (page: Int) in marks.highlights(in: model.bookID).compactMap { model.range($0.range, onPage: page) } }
        #expect(onPage(0) == [(model.pages[0].count - 3)..<model.pages[0].count])
        #expect(onPage(1) == [0..<5])
        #expect(onPage(2).isEmpty)
    }

    @Test func theCursorChoosesTheSentenceOnlyWhileItIsOnScreen() async throws {
        let (model, _) = try await openBook()
        #expect(model.cursorOnScreen == nil, "no word has been tapped")
        let word = try #require(model.moveCursor(to: 40))
        #expect(model.cursorOnScreen == word)
        let sentence = try #require(MarkText.sentence(at: word.lowerBound, in: model.text, language: model.language))
        #expect(sentence.contains(word.lowerBound))
        #expect((model.text as NSString).substring(with: NSRange(location: sentence.lowerBound, length: sentence.count)).hasSuffix("."))

        model.turn(by: 2)
        #expect(model.cursorOnScreen == nil, "the cursor's word is pages back")
        #expect(model.startOffset == model.pages[2].lowerBound)
    }

    @Test func openingAMarkShowsItsPage() async throws {
        let (model, library) = try await openBook()
        let place = model.pages[4].lowerBound + 20
        model.moveCursor(to: place)
        #expect(model.spread == 4)
        #expect(model.pageNumber(containing: place) == 5)
        #expect(library.book(id: model.bookID)?.position ?? 0 >= model.pages[4].lowerBound)
    }
}
