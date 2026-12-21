import Foundation
import Observation

/// The reader's highlights, notes and bookmarks. They are saved on the device and synced
/// between devices through the same key-value store as the library, one record per book.
///
/// Two devices can mark the same book before they hear of each other, so a book's record
/// is never taken whole: marks are merged one by one, and for each the later change wins.
@MainActor
@Observable
final class MarkStore {
    /// Every mark by book and by id, including removed ones kept so the removal can sync.
    private(set) var records: [String: [String: Mark]] = [:]
    /// When each book's marks were last cleared, because the book was removed from the
    /// library. Marks last changed at or before that time are gone, on whichever device
    /// they were made, including ones this device had not heard of when it cleared them.
    private(set) var cleared: [String: Date] = [:]
    /// True once iCloud reports the store is too big to sync. Changes stay on this device.
    private(set) var syncIsFull = false

    @ObservationIgnored private let sync: any KeyValueSync
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date

    private static let localKey = "marks.records"
    private static let clearedKey = "marks.cleared"
    private static let syncPrefix = "marks."

    /// One book's marks as they are kept in the sync store.
    struct BookRecord: Codable, Equatable {
        var clearedAt: Date?
        var marks: [Mark] = []
    }

    init(sync: any KeyValueSync, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.sync = sync
        self.defaults = defaults
        self.now = now
        if let data = defaults.data(forKey: Self.localKey),
           let saved = try? JSONDecoder().decode([String: [String: Mark]].self, from: data) {
            records = saved
        }
        if let data = defaults.data(forKey: Self.clearedKey),
           let saved = try? JSONDecoder().decode([String: Date].self, from: data) {
            cleared = saved
        }
        // Listen before the first merge, which may write and hit the store's limit.
        sync.onExternalChange = { [weak self] in self?.mergeFromSync() }
        sync.onQuotaExceeded = { [weak self] in self?.syncIsFull = true }
        mergeFromSync()
    }

    // MARK: - Reading

    /// A book's marks in the order they come in the text.
    func marks(in bookID: String) -> [Mark] {
        (records[bookID] ?? [:]).values
            .filter { !$0.isDeleted }
            .sorted { ($0.start, $0.createdAt) < ($1.start, $1.createdAt) }
    }

    func highlights(in bookID: String) -> [Mark] {
        marks(in: bookID).filter { $0.kind == .highlight }
    }

    func bookmarks(in bookID: String) -> [Mark] {
        marks(in: bookID).filter { $0.kind == .bookmark }
    }

    /// The highlight that covers a text offset, if there is one.
    func highlight(at offset: Int, in bookID: String) -> Mark? {
        highlights(in: bookID).first { $0.range.contains(offset) }
    }

    /// The bookmarks on a stretch of the book, such as the pages on screen. A change of
    /// page size can put two that were pages apart on screen together.
    func bookmarks(in range: Range<Int>, of bookID: String) -> [Mark] {
        bookmarks(in: bookID).filter { range.contains($0.start) }
    }

    /// The mark as it is now, or `nil` once it has been removed, here or on another device.
    func current(_ mark: Mark) -> Mark? {
        guard let record = records[mark.bookID]?[mark.id], !record.isDeleted else { return nil }
        return record
    }

    // MARK: - Changes

    /// Highlights a passage. One already highlighted is returned as it is, and one that
    /// overlaps other highlights takes them in, keeping the first note among them.
    @discardableResult
    func highlight(_ range: Range<Int>, in bookID: String) -> Mark? {
        guard !range.isEmpty, range.lowerBound >= 0 else { return nil }
        let touching = highlights(in: bookID).filter { $0.range.overlaps(range) }
        if let same = touching.first(where: { $0.range.lowerBound <= range.lowerBound && $0.range.upperBound >= range.upperBound }) {
            return same
        }
        let date = now()
        let covered = touching.reduce(range) { min($0.lowerBound, $1.range.lowerBound)..<max($0.upperBound, $1.range.upperBound) }
        let mark = Mark(
            id: UUID().uuidString, bookID: bookID, kind: .highlight, start: covered.lowerBound, length: covered.count,
            note: touching.compactMap(\.note).first, createdAt: touching.map(\.createdAt).min() ?? date, updatedAt: date)
        store(touching.map { removed($0, at: date) } + [mark], in: bookID)
        return mark
    }

    /// Bookmarks a place in a book. A place already bookmarked keeps the bookmark it has.
    @discardableResult
    func addBookmark(at offset: Int, in bookID: String) -> Mark {
        let place = max(offset, 0)
        if let existing = bookmarks(in: bookID).first(where: { $0.start == place }) { return existing }
        let date = now()
        let mark = Mark(
            id: UUID().uuidString, bookID: bookID, kind: .bookmark, start: place, length: 0, createdAt: date, updatedAt: date)
        store([mark], in: bookID)
        return mark
    }

    /// Writes, changes or, with `nil` or nothing but spaces, removes a highlight's note.
    /// - Returns: False when the highlight is no longer there to take a note, as when
    ///   another device removed it while the note was being written. Nothing is saved then.
    @discardableResult
    func setNote(_ note: String?, for mark: Mark) -> Bool {
        guard var record = current(mark), record.kind == .highlight else { return false }
        let cleaned = Mark.cleaned(note: note)
        guard record.note != cleaned else { return true }
        record.note = cleaned
        record.updatedAt = now()
        store([record], in: mark.bookID)
        return true
    }

    func remove(_ mark: Mark) {
        guard let record = current(mark) else { return }
        store([removed(record, at: now())], in: mark.bookID)
    }

    /// Removes every mark in a book, when the book itself is removed from the library:
    /// the ones here, and any made on another device that this one has yet to hear of.
    /// Marks made after this, in the book added again, are kept.
    func removeAll(in bookID: String) {
        cleared[bookID] = now()
        store([], in: bookID)
    }

    /// A removed mark keeps its place and time, and nothing the reader wrote.
    private func removed(_ mark: Mark, at date: Date) -> Mark {
        var mark = mark
        mark.isDeleted = true
        mark.note = nil
        mark.updatedAt = date
        return mark
    }

    // MARK: - Sync

    private func store(_ marks: [Mark], in bookID: String) {
        var book = records[bookID] ?? [:]
        for mark in marks {
            book[mark.id] = mark
        }
        records[bookID] = book.isEmpty ? nil : book
        // Another device's marks may be in the store and not yet merged here; they are kept.
        let remote = remoteRecords()[bookID] ?? BookRecord()
        absorb(remote, into: bookID)
        saveLocally()
        upload(bookID, over: remote)
    }

    private func saveLocally() {
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.localKey)
        defaults.set(try? JSONEncoder().encode(cleared), forKey: Self.clearedKey)
    }

    private func remoteRecords() -> [String: BookRecord] {
        var found: [String: BookRecord] = [:]
        for (key, data) in sync.allRecords() where key.hasPrefix(Self.syncPrefix) {
            guard let record = try? JSONDecoder().decode(BookRecord.self, from: data) else { continue }
            found[String(key.dropFirst(Self.syncPrefix.count))] = record
        }
        return found
    }

    /// Takes in marks from other devices and sends up any this device has that are newer
    /// or that the store has not seen. Removals older than the library's retention are
    /// forgotten first, which keeps the store under iCloud's limits.
    func mergeFromSync() {
        let remote = remoteRecords()
        var changed = pruneDeletions()
        let books = Set(remote.keys).union(records.keys).union(cleared.keys)
        for bookID in books where absorb(remote[bookID] ?? BookRecord(), into: bookID) {
            changed = true
        }
        let stale = books.filter { needsUpload($0, over: remote[$0] ?? BookRecord()) }
        // An upload is a retry: the warning can go, and a refused upload sets it again.
        if !stale.isEmpty { syncIsFull = false }
        for bookID in stale {
            upload(bookID, over: remote[bookID] ?? BookRecord())
        }
        if changed { saveLocally() }
    }

    private var cutoff: Date {
        now().addingTimeInterval(-LibraryStore.deletionRetention)
    }

    private func isExpired(_ mark: Mark) -> Bool {
        mark.isDeleted && mark.updatedAt < cutoff
    }

    /// Takes in the store's copy of a book's marks, mark by mark, the later change winning,
    /// and the later of the two clearings, which does away with every mark not changed since.
    /// Returns true when anything here changed.
    @discardableResult
    private func absorb(_ remote: BookRecord, into bookID: String) -> Bool {
        var changed = false
        if let theirs = remote.clearedAt, theirs >= cutoff, (cleared[bookID] ?? .distantPast) < theirs {
            cleared[bookID] = theirs
            changed = true
        }
        let clearedAt = cleared[bookID] ?? .distantPast
        var ours = records[bookID] ?? [:]
        for theirs in remote.marks
        where !isExpired(theirs) && theirs.updatedAt > clearedAt && (ours[theirs.id]?.updatedAt ?? .distantPast) < theirs.updatedAt {
            ours[theirs.id] = theirs
            changed = true
        }
        let kept = ours.filter { $0.value.updatedAt > clearedAt }
        if kept.count != ours.count { changed = true }
        if changed { records[bookID] = kept.isEmpty ? nil : kept }
        return changed
    }

    /// A book's marks as this device would have the sync store hold them.
    private func record(for bookID: String) -> BookRecord {
        BookRecord(clearedAt: cleared[bookID], marks: (records[bookID] ?? [:]).values.sorted { $0.id < $1.id })
    }

    /// True when what this device holds for a book differs from the sync store's copy:
    /// a mark the store lacks or holds an older copy of, a clearing it has not heard of,
    /// or removals in it that are old enough to forget.
    private func needsUpload(_ bookID: String, over remote: BookRecord) -> Bool {
        let ours = record(for: bookID)
        return ours.clearedAt != remote.clearedAt || ours.marks != remote.marks.sorted { $0.id < $1.id }
    }

    /// Sends a book's marks up, or clears its record when there is nothing left to say.
    private func upload(_ bookID: String, over remote: BookRecord) {
        guard needsUpload(bookID, over: remote) else { return }
        let key = Self.syncPrefix + bookID
        let ours = record(for: bookID)
        if ours == BookRecord() {
            sync.remove(forKey: key)
        } else if let data = try? JSONEncoder().encode(ours) {
            sync.set(data, forKey: key)
        }
    }

    /// Forgets removed marks, and clearings, older than the library's retention. A device
    /// that stays offline longer than that may bring a removed mark back, as with books.
    /// Returns true when anything was forgotten.
    @discardableResult
    func pruneDeletions() -> Bool {
        var pruned = false
        for (bookID, marks) in records {
            let kept = marks.filter { !isExpired($0.value) }
            guard kept.count != marks.count else { continue }
            records[bookID] = kept.isEmpty ? nil : kept
            pruned = true
        }
        for (bookID, date) in cleared where date < cutoff {
            cleared[bookID] = nil
            pruned = true
        }
        return pruned
    }
}
