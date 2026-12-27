import Foundation
import Observation

/// The user's books: what is in the library, where each one is saved, and how far
/// the reader has got. Records sync between devices through iCloud's key-value store. The
/// text of a book from a file of the reader's own syncs through CloudKit; a book from a
/// catalogue is downloaded again on each device.
@MainActor
@Observable
final class LibraryStore {
    /// Every record, including removed ones kept so the removal can sync.
    private(set) var records: [String: Book] = [:]
    /// Ids of catalog entries being downloaded.
    private(set) var downloading: Set<String> = []
    /// True once iCloud reports the library is too big to sync. Changes stay on this device.
    private(set) var syncIsFull = false
    /// How many times each book's text has been saved on this device since launch. A reader
    /// that could not open a book watches it, to try again when the text arrives: as when a
    /// book from a file, synced from another device, has its file opened here.
    private(set) var textRevisions: [String: Int] = [:]

    /// How long a removed book's record is kept so the removal reaches other devices. After
    /// that it is deleted, which keeps the library under iCloud's key-value limits. A device
    /// that stays offline longer than this may bring a removed book back.
    static let deletionRetention: TimeInterval = 90 * 24 * 60 * 60

    /// The books to show, most recently read or added first.
    var books: [Book] {
        records.values.filter { !$0.isDeleted }.sorted { $0.updatedAt > $1.updatedAt }
    }

    @ObservationIgnored private let catalog: any BookCatalog
    @ObservationIgnored private let sync: any KeyValueSync
    @ObservationIgnored private let cloud: any CloudSync
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let now: () -> Date

    private static let localKey = "library.records"
    private static let syncPrefix = "book."

    init(
        catalog: any BookCatalog,
        sync: any KeyValueSync,
        cloud: any CloudSync = NoCloudSync(),
        defaults: UserDefaults = .standard,
        directory: URL = URL.applicationSupportDirectory.appending(path: "Books"),
        now: @escaping () -> Date = Date.init
    ) {
        self.catalog = catalog
        self.sync = sync
        self.cloud = cloud
        self.defaults = defaults
        self.directory = directory
        self.now = now

        if let data = defaults.data(forKey: Self.localKey),
           let saved = try? JSONDecoder().decode([String: Book].self, from: data) {
            records = saved
        }
        // Listen before the first merge, which may write and hit the store's limit.
        sync.onExternalChange = { [weak self] in self?.mergeFromSync() }
        sync.onQuotaExceeded = { [weak self] in self?.syncIsFull = true }
        mergeFromSync()
        cloud.register(self, kind: Self.textKind)
    }

    func contains(_ entry: CatalogEntry) -> Bool {
        records[entry.id]?.isDeleted == false
    }

    func book(id: String?) -> Book? {
        guard let id, let book = records[id], !book.isDeleted else { return nil }
        return book
    }

    /// The book to act on for a window: the one selected there, or else the most recent.
    func book(preferring id: String?) -> Book? {
        book(id: id) ?? books.first
    }

    // MARK: - Changes

    /// Downloads a book's text and adds it to the library.
    func add(_ entry: CatalogEntry) async throws {
        guard !contains(entry), !downloading.contains(entry.id) else { return }
        downloading.insert(entry.id)
        defer { downloading.remove(entry.id) }

        let (content, source) = try await catalog.content(from: entry.sources)
        // Sync may have brought the book in from another device during the download.
        // That record holds a reading position, so it stays.
        if let synced = book(id: entry.id) {
            if synced.source == source {
                try? save(content, for: entry.id)
            }
            return
        }
        try save(content, for: entry.id)
        let date = now()
        store(Book(
            id: entry.id, title: entry.title, author: entry.author, year: entry.year, coverID: entry.coverID,
            source: source, addedAt: date, length: content.text.utf16.count, updatedAt: date,
            language: Self.language(of: source)))
    }

    /// Adds a book read from a file of the reader's own, and returns its id.
    ///
    /// The id comes from the text, so the same file opened on another device is the same
    /// book: its record, place and marks sync, and opening the file there supplies the
    /// text, which goes up to iCloud so the reader's other devices have it too. Opening a
    /// file already in the library changes nothing but to put its text back if it was missing.
    @discardableResult
    func add(_ imported: ImportedBook, fileName: String) throws -> Book.ID {
        let id = imported.id
        try save(imported.content, for: id)
        // Sent once the book's record is in place, which says it is a book from a file.
        defer { cloud.changed(kind: Self.textKind, key: id) }
        let length = imported.content.text.utf16.count
        if var existing = book(id: id) {
            if existing.length != length {
                existing.length = length
                store(existing, touching: false)
            }
            return id
        }
        let date = now()
        store(Book(
            id: id, title: imported.title, author: imported.author, year: nil, coverID: nil,
            source: .file(fileName), addedAt: date, length: length, updatedAt: date, language: imported.language))
        return id
    }

    /// True when a book's text is on this device. A book opened from a file on another
    /// device arrives without it.
    func hasText(for book: Book) -> Bool {
        FileManager.default.fileExists(atPath: textURL(for: book.id).path)
    }

    func remove(_ book: Book) {
        guard var record = records[book.id] else { return }
        record.isDeleted = true
        record.updatedAt = now()
        store(record)
        removeFiles(for: book.id)
        if book.source.isFile {
            cloud.deleted(kind: Self.textKind, key: book.id)
        }
    }

    /// Saves the reader's place in a book.
    func setPosition(_ position: Int, for bookID: String) {
        guard var record = records[bookID], !record.isDeleted, record.position != position else { return }
        record.position = max(0, position)
        record.updatedAt = now()
        store(record)
    }

    // MARK: - Text

    /// The language a source's books are in, where the source has books in only one.
    static func language(of source: TextSource) -> String? {
        if case .aozora = source { return "ja" }
        return nil
    }

    /// The book's text. A book that arrived from another device is downloaded on first open.
    func text(for book: Book) async throws -> String {
        try await content(for: book).text
    }

    /// The book's text and its furigana, if it has any.
    func content(for book: Book) async throws -> BookContent {
        if let saved = try? String(contentsOf: textURL(for: book.id), encoding: .utf8) {
            let ruby = (try? Data(contentsOf: rubyURL(for: book.id))).flatMap { try? JSONDecoder().decode([RubySpan].self, from: $0) }
            return BookContent(text: saved, ruby: ruby ?? [])
        }
        let (content, _) = try await catalog.content(from: [book.source])
        let text = content.text
        // While downloading, another device may have moved the book to another edition, or
        // deleted it. Text from the old source must not be saved under the book's ID.
        guard let current = self.book(id: book.id), current.source == book.source else {
            throw CancellationError()
        }
        try save(content, for: book.id)
        if var record = records[book.id], record.length != text.utf16.count {
            record.length = text.utf16.count
            store(record, touching: false)
        }
        return content
    }

    private func textURL(for id: String) -> URL {
        directory.appending(path: "\(id).txt")
    }

    /// Furigana is kept beside the text, which stays plain so it reads the same everywhere.
    private func rubyURL(for id: String) -> URL {
        directory.appending(path: "\(id).ruby.json")
    }

    private func save(_ content: BookContent, for id: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try content.text.write(to: textURL(for: id), atomically: true, encoding: .utf8)
        if content.ruby.isEmpty {
            try? FileManager.default.removeItem(at: rubyURL(for: id))
        } else {
            try JSONEncoder().encode(content.ruby).write(to: rubyURL(for: id), options: .atomic)
        }
        textRevisions[id, default: 0] += 1
    }

    private func removeFiles(for id: String) {
        try? FileManager.default.removeItem(at: textURL(for: id))
        try? FileManager.default.removeItem(at: rubyURL(for: id))
    }

    // MARK: - Sync

    private func store(_ book: Book, touching: Bool = true) {
        records[book.id] = book
        saveLocally()
        if touching, let data = try? JSONEncoder().encode(book) {
            sync.set(data, forKey: Self.syncPrefix + book.id)
        }
    }

    private func saveLocally() {
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.localKey)
    }

    /// Takes in records from other devices and sends up any this device has that are newer.
    /// For each book the record changed most recently wins. Expired removals are pruned
    /// before uploading, so a full store has room for this device's new books.
    func mergeFromSync() {
        let remote = sync.allRecords()
            .filter { $0.key.hasPrefix(Self.syncPrefix) }
            .compactMap { try? JSONDecoder().decode(Book.self, from: $0.value) }
        var remoteByID: [String: Book] = [:]
        for book in remote {
            remoteByID[book.id] = book
        }

        var changed = false
        for (id, theirs) in remoteByID where (records[id]?.updatedAt ?? .distantPast) < theirs.updatedAt {
            // Saved text belongs to one source: positions in another edition do not match it.
            // A file's id is made from its text: whatever each device's copy was called, it is the same text.
            // A file book's text may come through CloudKit before its record does: with no
            // record here yet, that text is the book's.
            let ourSource = records[id]?.source
            let sameText = ourSource == theirs.source || ((ourSource?.isFile ?? true) && theirs.source.isFile)
            if theirs.isDeleted || !sameText {
                removeFiles(for: id)
            }
            records[id] = theirs
            changed = true
        }
        let pruned = pruneDeletions()
        let uploads = records.filter { id, ours in (remoteByID[id]?.updatedAt ?? .distantPast) < ours.updatedAt }
        // Pruning frees room, and an upload is a retry: either way the warning can go, and a
        // refused upload below sets it again. A merge that does neither leaves it showing.
        if pruned || !uploads.isEmpty {
            syncIsFull = false
        }
        for (id, ours) in uploads {
            if let data = try? JSONEncoder().encode(ours) {
                sync.set(data, forKey: Self.syncPrefix + id)
            }
        }
        if pruned || changed {
            saveLocally()
        }
    }

    /// Forgets removed books whose removal is older than `deletionRetention`, here and in
    /// the sync store. Returns true when anything was forgotten.
    @discardableResult
    func pruneDeletions() -> Bool {
        let cutoff = now().addingTimeInterval(-Self.deletionRetention)
        let expired = records.values.filter { $0.isDeleted && $0.updatedAt < cutoff }.map(\.id)
        for id in expired {
            records[id] = nil
            sync.remove(forKey: Self.syncPrefix + id)
        }
        // Records another device synced but this one never merged, such as ones it found
        // already expired, are cleared too.
        for (key, data) in sync.allRecords() where key.hasPrefix(Self.syncPrefix) {
            if let book = try? JSONDecoder().decode(Book.self, from: data), book.isDeleted, book.updatedAt < cutoff {
                sync.remove(forKey: key)
            }
        }
        return !expired.isEmpty
    }
}

// MARK: - The text of books from files

extension LibraryStore: CloudParticipant {
    static let textKind = "text"

    /// A book from a file whose text is on this device. Books from a catalogue are left out:
    /// each device downloads its own copy.
    private func fileBookWithText(_ id: String) -> Book? {
        guard let book = book(id: id), book.source.isFile, hasText(for: book) else { return nil }
        return book
    }

    func cloudKeys() -> [String] {
        records.keys.filter { fileBookWithText($0) != nil }
    }

    func cloudPayload(forKey key: String) -> CloudPayload? {
        guard let book = fileBookWithText(key) else { return nil }
        var files = ["text": textURL(for: key)]
        if FileManager.default.fileExists(atPath: rubyURL(for: key).path) {
            files["ruby"] = rubyURL(for: key)
        }
        // A file book's id is made from its text, so its text never changes.
        return CloudPayload(modified: book.addedAt, files: files)
    }

    /// The text of a book opened from a file on another device. Its record may come before
    /// or after it, through the key-value store; either way the reader opens the book once
    /// both are here.
    func received(_ payload: CloudPayload, forKey key: String) {
        // A copy newer than the removal is the book opened again, whose record is on its way.
        if let ours = records[key], ours.isDeleted, payload.modified <= ours.updatedAt { return }
        guard !FileManager.default.fileExists(atPath: textURL(for: key).path),
              let textURL = payload.files["text"],
              let text = try? String(contentsOf: textURL, encoding: .utf8) else { return }
        let ruby = payload.files["ruby"]
            .flatMap { try? Data(contentsOf: $0) }
            .flatMap { try? JSONDecoder().decode([RubySpan].self, from: $0) } ?? []
        try? save(BookContent(text: text, ruby: ruby), for: key)
    }

    /// Removing the book removes its text, through the library's own records.
    func removed(key: String) {}
}
