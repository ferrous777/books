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
    /// True once iCloud reports the store is too big to sync. Changes stay on this device.
    private(set) var syncIsFull = false

    @ObservationIgnored private let sync: any KeyValueSync
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date

    private static let localKey = "marks.records"
    private static let syncPrefix = "marks."

    init(sync: any KeyValueSync, defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.sync = sync
        self.defaults = defaults
        self.now = now
        if let data = defaults.data(forKey: Self.localKey),
           let saved = try? JSONDecoder().decode([String: [String: Mark]].self, from: data) {
            records = saved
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

    /// The bookmarks on a stretch of the book, such as the pages on screen.
    func bookmarks(in range: Range<Int>, of bookID: String) -> [Mark] {
        bookmarks(in: bookID).filter { range.contains($0.start) }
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
        var changed = touching.map { old in
            var old = old
            old.isDeleted = true
            old.note = nil
            old.updatedAt = date
            return old
        }
        changed.append(mark)
        store(changed, in: bookID)
        return mark
    }

    /// Bookmarks a place, unless the stretch on screen already holds a bookmark, when
    /// those are removed instead. Returns true when the place is now bookmarked.
    @discardableResult
    func toggleBookmark(at offset: Int, onScreen range: Range<Int>, in bookID: String) -> Bool {
        let date = now()
        let existing = bookmarks(in: range, of: bookID)
        guard existing.isEmpty else {
            store(existing.map { removed($0, at: date) }, in: bookID)
            return false
        }
        store([Mark(
            id: UUID().uuidString, bookID: bookID, kind: .bookmark, start: max(offset, 0), length: 0,
            createdAt: date, updatedAt: date)], in: bookID)
        return true
    }

    /// Writes, changes or, with `nil` or nothing but spaces, removes a highlight's note.
    func setNote(_ note: String?, for mark: Mark) {
        guard var record = records[mark.bookID]?[mark.id], !record.isDeleted, record.kind == .highlight else { return }
        let cleaned = Mark.cleaned(note: note)
        guard record.note != cleaned else { return }
        record.note = cleaned
        record.updatedAt = now()
        store([record], in: mark.bookID)
    }

    func remove(_ mark: Mark) {
        guard let record = records[mark.bookID]?[mark.id], !record.isDeleted else { return }
        store([removed(record, at: now())], in: mark.bookID)
    }

    /// Removes every mark in a book, when the book itself is removed from the library.
    func removeAll(in bookID: String) {
        let date = now()
        let live = (records[bookID] ?? [:]).values.filter { !$0.isDeleted }
        guard !live.isEmpty else { return }
        store(live.map { removed($0, at: date) }, in: bookID)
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
        records[bookID] = book
        // Another device's marks may be in the store and not yet merged here; they are kept.
        let remote = remoteMarks()[bookID] ?? []
        absorb(remote, into: bookID)
        saveLocally()
        // A change is a fresh try at syncing; a refused upload sets the warning again.
        syncIsFull = false
        upload(bookID, over: remote)
    }

    private func saveLocally() {
        defaults.set(try? JSONEncoder().encode(records), forKey: Self.localKey)
    }

    private func remoteMarks() -> [String: [Mark]] {
        var found: [String: [Mark]] = [:]
        for (key, data) in sync.allRecords() where key.hasPrefix(Self.syncPrefix) {
            guard let marks = try? JSONDecoder().decode([Mark].self, from: data) else { continue }
            found[String(key.dropFirst(Self.syncPrefix.count))] = marks
        }
        return found
    }

    /// Takes in marks from other devices and sends up any this device has that are newer
    /// or that the store has not seen. Removals older than the library's retention are
    /// forgotten first, which keeps the store under iCloud's limits.
    func mergeFromSync() {
        let remote = remoteMarks()
        var changed = pruneDeletions()
        let books = Set(remote.keys).union(records.keys)
        for bookID in books where absorb(remote[bookID] ?? [], into: bookID) {
            changed = true
        }
        let stale = books.filter { needsUpload($0, over: remote[$0] ?? []) }
        // An upload is a retry: the warning can go, and a refused upload sets it again.
        if !stale.isEmpty { syncIsFull = false }
        for bookID in stale {
            upload(bookID, over: remote[bookID] ?? [])
        }
        if changed { saveLocally() }
    }

    private var cutoff: Date {
        now().addingTimeInterval(-LibraryStore.deletionRetention)
    }

    private func isExpired(_ mark: Mark) -> Bool {
        mark.isDeleted && mark.updatedAt < cutoff
    }

    /// Takes in the store's copy of a book's marks, mark by mark, the later change winning.
    /// Returns true when anything here changed.
    @discardableResult
    private func absorb(_ remote: [Mark], into bookID: String) -> Bool {
        var ours = records[bookID] ?? [:]
        var changed = false
        for theirs in remote where !isExpired(theirs) && (ours[theirs.id]?.updatedAt ?? .distantPast) < theirs.updatedAt {
            ours[theirs.id] = theirs
            changed = true
        }
        if changed { records[bookID] = ours }
        return changed
    }

    /// True when this device has a mark the store lacks or holds an older copy of, or the
    /// store still holds removals old enough to forget.
    private func needsUpload(_ bookID: String, over remote: [Mark]) -> Bool {
        let ours = records[bookID] ?? [:]
        let theirs = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return remote.contains(where: isExpired) || ours.contains { id, mark in theirs[id] != mark }
    }

    /// Sends a book's marks up, or clears its record when none are left.
    private func upload(_ bookID: String, over remote: [Mark]) {
        guard needsUpload(bookID, over: remote) else { return }
        let key = Self.syncPrefix + bookID
        let ours = (records[bookID] ?? [:]).values.sorted { $0.id < $1.id }
        if ours.isEmpty {
            sync.remove(forKey: key)
        } else if let data = try? JSONEncoder().encode(ours) {
            sync.set(data, forKey: key)
        }
    }

    /// Forgets removed marks whose removal is older than the library's retention.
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
        return pruned
    }
}
