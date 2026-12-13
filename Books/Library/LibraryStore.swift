import Foundation
import Observation

/// The user's books: what is in the library, where each one is saved, and how far
/// the reader has got. Records sync between devices; book text stays on each device.
@MainActor
@Observable
final class LibraryStore {
    /// Every record, including removed ones kept so the removal can sync.
    private(set) var records: [String: Book] = [:]
    /// Ids of catalog entries being downloaded.
    private(set) var downloading: Set<String> = []
    /// True once iCloud reports the library is too big to sync. Changes stay on this device.
    private(set) var syncIsFull = false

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
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let now: () -> Date

    private static let localKey = "library.records"
    private static let syncPrefix = "book."

    init(
        catalog: any BookCatalog,
        sync: any KeyValueSync,
        defaults: UserDefaults = .standard,
        directory: URL = URL.applicationSupportDirectory.appending(path: "Books"),
        now: @escaping () -> Date = Date.init
    ) {
        self.catalog = catalog
        self.sync = sync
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

        let (text, source) = try await catalog.text(from: entry.sources)
        // Sync may have brought the book in from another device during the download.
        // That record holds a reading position, so it stays.
        if let synced = book(id: entry.id) {
            if synced.source == source {
                try? save(text, for: entry.id)
            }
            return
        }
        try save(text, for: entry.id)
        let date = now()
        store(Book(
            id: entry.id, title: entry.title, author: entry.author, year: entry.year, coverID: entry.coverID,
            source: source, addedAt: date, length: text.utf16.count, updatedAt: date))
    }

    func remove(_ book: Book) {
        guard var record = records[book.id] else { return }
        record.isDeleted = true
        record.updatedAt = now()
        store(record)
        try? FileManager.default.removeItem(at: textURL(for: book.id))
    }

    /// Saves the reader's place in a book.
    func setPosition(_ position: Int, for bookID: String) {
        guard var record = records[bookID], !record.isDeleted, record.position != position else { return }
        record.position = max(0, position)
        record.updatedAt = now()
        store(record)
    }

    // MARK: - Text

    /// The book's text. A book that arrived from another device is downloaded on first open.
    func text(for book: Book) async throws -> String {
        if let saved = try? String(contentsOf: textURL(for: book.id), encoding: .utf8) {
            return saved
        }
        let (text, _) = try await catalog.text(from: [book.source])
        // While downloading, another device may have moved the book to another edition, or
        // deleted it. Text from the old source must not be saved under the book's ID.
        guard let current = self.book(id: book.id), current.source == book.source else {
            throw CancellationError()
        }
        try save(text, for: book.id)
        if var record = records[book.id], record.length != text.utf16.count {
            record.length = text.utf16.count
            store(record, touching: false)
        }
        return text
    }

    private func textURL(for id: String) -> URL {
        directory.appending(path: "\(id).txt")
    }

    private func save(_ text: String, for id: String) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try text.write(to: textURL(for: id), atomically: true, encoding: .utf8)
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
            if theirs.isDeleted || records[id]?.source != theirs.source {
                try? FileManager.default.removeItem(at: textURL(for: id))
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
