import CloudKit
import Foundation
import LanguageKit
import Testing
@testable import Books

/// Two devices on one iCloud account, sharing an in-memory server.
@MainActor
struct CloudSyncTests {
    let server = LocalCloud.Server()
    let keyValues = LocalKeyValueSync()

    private func defaults() -> UserDefaults {
        let name = "BooksTests-cloud-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    private func folder() -> URL {
        URL.temporaryDirectory.appending(path: "BooksTests-cloud-\(UUID().uuidString)")
    }

    private func library(_ cloud: LocalCloud) -> LibraryStore {
        LibraryStore(
            catalog: StubCatalog(failsDownloads: true), sync: keyValues, cloud: cloud,
            defaults: defaults(), directory: folder())
    }

    // MARK: - Records

    /// CloudKit throws, stopping the app, on a field name with anything but letters, digits
    /// and underscores in it.
    @Test func fileFieldNamesAreOnesCloudKitTakes() {
        let record = CKRecord(recordType: "Item")
        for name in ["text", "ruby"] {
            record[CloudKitSync.filePrefix + name] = "x" as NSString
        }
        #expect(record.allKeys().count == 2)
    }

    // MARK: - Books from files

    @Test func aBookFromAFileArrivesOnTheOtherDeviceWithItsText() async throws {
        let phone = library(LocalCloud(server: server))
        let pad = library(LocalCloud(server: server))
        let imported = try ImportedBook.read(Data(ImportedLibraryTests.text.utf8), named: "Mine.txt")

        let id = try phone.add(imported, fileName: "Mine.txt")
        pad.mergeFromSync()

        let book = try #require(pad.book(id: id))
        #expect(pad.hasText(for: book))
        #expect(try await pad.text(for: book) == imported.content.text)
    }

    @Test func aDeviceJoiningLaterGetsTheTextToo() async throws {
        let phone = library(LocalCloud(server: server))
        let id = try phone.add(try ImportedBook.read(Data(ImportedLibraryTests.text.utf8), named: "Mine.txt"), fileName: "Mine.txt")

        let pad = library(LocalCloud(server: server))
        let book = try #require(pad.book(id: id))
        #expect(pad.hasText(for: book))
    }

    /// A book removed everywhere and opened again on the phone: its text and its record
    /// reach the pad in either order. Text from before the removal stays away.
    @Test(arguments: [true, false])
    func aBookOpenedAgainArrivesInEitherOrder(textFirst: Bool) throws {
        let pad = library(LocalCloud(server: server))
        let imported = try ImportedBook.read(Data(ImportedLibraryTests.text.utf8), named: "Mine.txt")
        let id = try pad.add(imported, fileName: "Mine.txt")
        let old = try #require(server.record(kind: "text", key: id))
        let text = folder()
        try FileManager.default.createDirectory(at: text, withIntermediateDirectories: true)
        let file = text.appending(path: "text")
        try Data(imported.content.text.utf8).write(to: file)
        pad.remove(try #require(pad.book(id: id)))

        pad.received(CloudPayload(modified: old.modified, files: ["text": file]), forKey: id)
        let later = Date().addingTimeInterval(60)
        let record = Book(
            id: id, title: "Mine", author: "", year: nil, coverID: nil, source: .file("Mine.txt"),
            addedAt: later, length: imported.content.text.utf16.count, updatedAt: later, language: nil)
        #expect(!pad.hasText(for: record), "it was removed after that copy was made")

        let again = CloudPayload(modified: later, files: ["text": file])
        keyValues.set(try JSONEncoder().encode(record), forKey: "book." + id)
        if textFirst { pad.received(again, forKey: id) }
        pad.mergeFromSync()
        if !textFirst { pad.received(again, forKey: id) }
        #expect(pad.book(id: id) != nil)
        #expect(pad.hasText(for: record))
    }

    // MARK: - Whose library it is

    @MainActor
    private final class Phone {
        var account: String?
        var isOffline = false
    }

    private func owner(_ phone: Phone, defaults: UserDefaults) -> LibraryOwner {
        LibraryOwner(defaults: defaults, retryDelay: .milliseconds(5)) {
            if phone.isOffline { throw CKError(.networkUnavailable) }
            return phone.account
        }
    }

    @Test func anotherAccountGetsNothingUnlessTheReaderSaysSo() async throws {
        let phone = Phone()
        phone.account = "A"
        let defaults = defaults()
        let owner = owner(phone, defaults: defaults)
        // One store stands for whichever account is signed in, as iCloud's does.
        let base = LocalKeyValueSync()
        let library = LibraryStore(
            catalog: StubCatalog(failsDownloads: true), sync: OwnedKeyValueSync(base, owner: owner),
            defaults: defaults, directory: folder())
        let imported = try ImportedBook.read(Data(ImportedLibraryTests.text.utf8), named: "Mine.txt")
        let id = try library.add(imported, fileName: "Mine.txt")
        #expect(base.allRecords().isEmpty, "nothing goes up before the account is known")
        await owner.check().value
        #expect(owner.syncingAccount == "A")
        let mine = base.allRecords()
        #expect(mine.count == 1)

        // A signs out and B signs in, whose store holds a book of their own.
        phone.account = nil
        await owner.check().value
        #expect(owner.state == .signedOut)
        mine.keys.forEach { base.remove(forKey: $0) }
        let theirs = Book(
            id: "theirs", title: "Theirs", author: "", year: nil, coverID: nil, source: .file("Theirs.txt"),
            addedAt: .now, length: 1, updatedAt: .now, language: nil)
        base.set(try JSONEncoder().encode(theirs), forKey: "book.theirs")
        phone.account = "B"
        await owner.check().value
        #expect(owner.isAnothers)
        base.onExternalChange?()
        library.mergeFromSync()
        #expect(Array(base.allRecords().keys) == ["book.theirs"])
        #expect(library.books.map(\.id) == [id])

        // Opened again it is the same, and A coming back syncs again.
        let reopened = self.owner(phone, defaults: defaults)
        await reopened.check().value
        #expect(reopened.isAnothers)
        base.remove(forKey: "book.theirs")
        phone.account = "A"
        await owner.check().value
        #expect(base.allRecords().keys == mine.keys)

        // Straight to B, who takes the library on.
        phone.account = "B"
        await owner.check().value
        base.remove(forKey: mine.keys.first ?? "")
        owner.adopt()
        #expect(owner.syncingAccount == "B")
        #expect(base.allRecords().keys == mine.keys)
    }

    @Test func nothingSyncsUntilICloudCanSayWhoIsSignedIn() async {
        let phone = Phone()
        phone.account = "A"
        phone.isOffline = true
        let owner = owner(phone, defaults: defaults())
        let check = owner.check()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(owner.state == .unknown)
        phone.isOffline = false
        await check.value
        #expect(owner.syncingAccount == "A")
    }

    /// Under another account CloudKit is never started, and changes wait for the library's own.
    @Test func changesWaitWhileCloudKitIsNotRunning() async {
        let phone = Phone()
        phone.account = "B"
        let defaults = defaults()
        defaults.set("A", forKey: "sync.owner")
        let owner = owner(phone, defaults: defaults)
        let folder = folder()
        let cloud = CloudKitSync(owner: owner, folder: folder)
        cloud.start()
        await owner.check().value
        cloud.changed(kind: "lesson", key: "emma.1")
        cloud.changed(kind: "text", key: "mine")
        cloud.deleted(kind: "text", key: "mine")
        #expect(CloudKitSync(owner: owner, folder: folder).waiting == ["lesson.emma.1": false, "text.mine": true])
    }

    @Test func booksAlreadyInTheLibraryGoUpWhenSyncingBegins() throws {
        let directory = folder()
        let phoneDefaults = defaults()
        let before = LibraryStore(
            catalog: StubCatalog(failsDownloads: true), sync: keyValues, defaults: phoneDefaults, directory: directory)
        let id = try before.add(try ImportedBook.read(Data(ImportedLibraryTests.text.utf8), named: "Old.txt"), fileName: "Old.txt")

        // The same library, relaunched with syncing.
        _ = LibraryStore(
            catalog: StubCatalog(failsDownloads: true), sync: keyValues, cloud: LocalCloud(server: server),
            defaults: phoneDefaults, directory: directory)
        #expect(server.record(kind: LibraryStore.textKind, key: id) != nil)
    }

    @Test func booksFromTheCatalogueAndRemovedBooksAreNotKept() async throws {
        let phone = LibraryStore(
            catalog: StubCatalog(), sync: keyValues, cloud: LocalCloud(server: server),
            defaults: defaults(), directory: folder())
        try await phone.add(StubCatalog().entries[0])
        #expect(server.records.isEmpty, "a catalogue book is downloaded again on each device")

        let id = try phone.add(try ImportedBook.read(Data(ImportedLibraryTests.text.utf8), named: "Mine.txt"), fileName: "Mine.txt")
        try phone.remove(#require(phone.book(id: id)))
        #expect(server.record(kind: LibraryStore.textKind, key: id) == nil)
    }

    // MARK: - Statistics

    @Test func readingOnTwoDevicesAddsUp() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let noon = calendar.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 12))!
        let phone = ReadingStatsStore(defaults: defaults(), calendar: calendar, cloud: LocalCloud(server: server))
        let pad = ReadingStatsStore(defaults: defaults(), calendar: calendar, cloud: LocalCloud(server: server))

        phone.record(.init(seconds: 600, pages: 5), at: noon)
        pad.record(.init(seconds: 300, pages: 2), at: noon)
        pad.markFinished("OL1W", at: noon)
        phone.markFinished("OL1W", at: noon.addingTimeInterval(60))

        for stats in [phone, pad] {
            #expect(stats.day(noon).seconds == 900)
            #expect(stats.day(noon).pages == 7)
            #expect(stats.booksFinished == 1)
        }
        #expect(phone.finished["OL1W"] == noon, "the first finish counts")
    }

    /// A new phone set up from the old one's backup, with both still in use.
    @Test func aDeviceSetUpFromABackupKeepsItsReadingApart() {
        let noon = Calendar.current.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 12))!
        let old = defaults(), new = defaults()
        let first = ReadingStatsStore(defaults: old, cloud: LocalCloud(server: server), hardwareID: "old")
        first.record(.init(seconds: 600, pages: 5), at: noon)
        for (key, value) in old.dictionaryRepresentation() where key.hasPrefix("reading.") { new.set(value, forKey: key) }

        let second = ReadingStatsStore(defaults: new, cloud: LocalCloud(server: server), hardwareID: "new")
        #expect(second.day(noon).seconds == 600, "the backup's reading is there, once")
        second.record(.init(seconds: 60, pages: 1), at: noon)
        first.record(.init(seconds: 30, pages: 1), at: noon)
        #expect(first.day(noon).seconds == 690)
        #expect(second.day(noon).seconds == 690)

        let again = ReadingStatsStore(defaults: new, hardwareID: "new")
        #expect(again.day(noon).seconds == 690, "and still after a relaunch")
    }

    @Test func dataErasedInICloudSettingsIsNotSentUpAgain() {
        #expect(!CloudKitSync.sendsEverythingAgain(after: .purged))
        #expect(CloudKitSync.sendsEverythingAgain(after: .deleted))
        #expect(!CloudKitSync.sendsEverythingAgain(after: .encryptedDataReset))
    }

    @Test func onlyALaterChangeIsSentAgainOverTheServers() {
        func record(_ time: TimeInterval?) -> CKRecord {
            let record = CKRecord(recordType: "Item")
            record["modified"] = time.map(Date.init(timeIntervalSince1970:))
            return record
        }
        #expect(CloudKitSync.isNewer(record(2), than: record(1)))
        #expect(!CloudKitSync.isNewer(record(1), than: record(2)))
        #expect(!CloudKitSync.isNewer(record(1), than: record(1)), "the same change")
        #expect(CloudKitSync.isNewer(record(1), than: record(nil)))
    }

    @Test func anotherDevicesReadingSurvivesARelaunch() {
        let padDefaults = defaults()
        let phone = ReadingStatsStore(defaults: defaults(), cloud: LocalCloud(server: server))
        _ = ReadingStatsStore(defaults: padDefaults, cloud: LocalCloud(server: server))
        phone.record(.init(seconds: 600, pages: 5))

        let relaunched = ReadingStatsStore(defaults: padDefaults)
        #expect(relaunched.totalPages == 5)
    }

    // MARK: - Training

    @Test func trainingSessionsFromBothDevicesAreKeptInOrder() {
        let phone = TrainingStore(defaults: defaults(), cloud: LocalCloud(server: server))
        let pad = TrainingStore(defaults: defaults(), cloud: LocalCloud(server: server))
        let early = TrainingRecord(date: Date(timeIntervalSince1970: 1_000), exercise: .timedDrill, wordsPerMinute: 250)
        let late = TrainingRecord(date: Date(timeIntervalSince1970: 2_000), exercise: .timedDrill, wordsPerMinute: 300)

        pad.add(late)
        phone.add(early)

        #expect(phone.records == [early, late])
        #expect(pad.records == [early, late])
        #expect(pad.currentSpeed == 300)
    }

    // MARK: - Lessons

    private static let lesson = SentenceLesson(translation: "A test.", words: [], characters: [], grammar: [])

    @Test func aLessonSavedOnOneDeviceIsThereOnTheOther() async throws {
        let phone = LessonSync(directory: folder(), cloud: LocalCloud(server: server))
        let pad = LessonSync(directory: folder(), cloud: LocalCloud(server: server))

        try phone.store.save(Self.lesson, bookID: "OL1W", sentence: "It is a test.", language: .english)
        // The save is sent from the main actor once it is free.
        for _ in 0..<10 { await Task.yield() }

        #expect(pad.store.lesson(bookID: "OL1W", sentence: "It is a test.", language: .english)?.lesson == Self.lesson)
    }

    @Test func theLessonSavedLastIsKept() throws {
        let phoneFolder = folder()
        let older = try LessonStore(directory: phoneFolder, now: { Date(timeIntervalSince1970: 1_000) })
            .save(Self.lesson, bookID: "OL1W", sentence: "It is a test.", language: .english)
        let padFolder = folder()
        let newer = SentenceLesson(translation: "A better test.", words: [], characters: [], grammar: [])
        try LessonStore(directory: padFolder, now: { Date(timeIntervalSince1970: 2_000) })
            .save(newer, bookID: "OL1W", sentence: "It is a test.", language: .english)

        // Both devices begin syncing with a lesson of their own for the sentence.
        let pad = LessonSync(directory: padFolder, cloud: LocalCloud(server: server))
        let phone = LessonSync(directory: phoneFolder, cloud: LocalCloud(server: server))

        #expect(older.lesson == Self.lesson)
        #expect(phone.store.lesson(bookID: "OL1W", sentence: "It is a test.", language: .english)?.lesson == newer)
        #expect(pad.store.lesson(bookID: "OL1W", sentence: "It is a test.", language: .english)?.lesson == newer)
    }
}
