import Foundation

/// A small key-value store shared between the user's devices.
@MainActor
protocol KeyValueSync: AnyObject {
    func allRecords() -> [String: Data]
    func set(_ data: Data, forKey key: String)
    func remove(forKey key: String)
    /// Called when another device changed the store.
    var onExternalChange: (@MainActor () -> Void)? { get set }
    /// Called when the store is over its size limit and stops taking changes.
    var onQuotaExceeded: (@MainActor () -> Void)? { get set }
}

/// iCloud's key-value store. Small and automatic: right for a library list and reading
/// positions, which are a few hundred bytes per book. Without an iCloud account it still
/// works as local storage. It holds at most 1,024 keys and 1 MB, so old deletion records
/// are pruned (see `LibraryStore`).
@MainActor
final class CloudKeyValueSync: KeyValueSync {
    private let store = NSUbiquitousKeyValueStore.default
    private var observer: Task<Void, Never>?
    var onExternalChange: (@MainActor () -> Void)?
    var onQuotaExceeded: (@MainActor () -> Void)?

    init() {
        observer = Task { [weak self] in
            let changes = NotificationCenter.default.notifications(
                named: NSUbiquitousKeyValueStore.didChangeExternallyNotification)
            for await change in changes {
                guard let self else { return }
                let reason = change.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
                if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
                    self.onQuotaExceeded?()
                } else {
                    self.onExternalChange?()
                }
            }
        }
        store.synchronize()
    }

    isolated deinit {
        observer?.cancel()
    }

    func allRecords() -> [String: Data] {
        store.dictionaryRepresentation.compactMapValues { $0 as? Data }
    }

    func set(_ data: Data, forKey key: String) {
        store.set(data, forKey: key)
    }

    func remove(forKey key: String) {
        store.removeObject(forKey: key)
    }
}

/// A store that stays on this device. Tests share one between two libraries to act as
/// two devices on the same account.
@MainActor
final class LocalKeyValueSync: KeyValueSync {
    private var records: [String: Data] = [:]
    var onExternalChange: (@MainActor () -> Void)?
    var onQuotaExceeded: (@MainActor () -> Void)?

    func allRecords() -> [String: Data] { records }

    func set(_ data: Data, forKey key: String) {
        records[key] = data
    }

    func remove(forKey key: String) {
        records[key] = nil
    }
}
