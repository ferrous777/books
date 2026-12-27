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
    private var observer: (any NSObjectProtocol)?
    var onExternalChange: (@MainActor () -> Void)?
    var onQuotaExceeded: (@MainActor () -> Void)?

    /// - Parameter onAccountChange: Called when another Apple Account's store takes this one's
    ///   place, instead of `onExternalChange`.
    init(onAccountChange: @escaping @MainActor () -> Void = {}) {
        // Registered before synchronizing, so no change or quota warning is missed.
        observer = NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification, object: store, queue: .main
        ) { [weak self] change in
            let reason = change.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
            MainActor.assumeIsolated {
                guard let self else { return }
                if reason == NSUbiquitousKeyValueStoreQuotaViolationChange {
                    self.onQuotaExceeded?()
                } else if reason == NSUbiquitousKeyValueStoreAccountChange {
                    onAccountChange()
                } else {
                    self.onExternalChange?()
                }
            }
        }
        store.synchronize()
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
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
    /// The most keys it holds, like iCloud's 1,024. A new key past it is refused and
    /// reported as over quota. `nil` holds any number.
    let capacity: Int?
    var onExternalChange: (@MainActor () -> Void)?
    var onQuotaExceeded: (@MainActor () -> Void)?

    init(capacity: Int? = nil) {
        self.capacity = capacity
    }

    func allRecords() -> [String: Data] { records }

    func set(_ data: Data, forKey key: String) {
        if let capacity, records[key] == nil, records.count >= capacity {
            onQuotaExceeded?()
            return
        }
        records[key] = data
    }

    func remove(forKey key: String) {
        records[key] = nil
    }
}
