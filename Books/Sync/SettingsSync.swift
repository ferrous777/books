import Foundation

/// Carries the reading settings between the user's devices: text size, furigana, vertical
/// writing, reading aloud, focus mode's pace and the search order. The settings stay in
/// `UserDefaults`, where `@AppStorage` reads them; this mirrors them into the shared store.
/// For each setting the one changed most recently wins.
@MainActor
final class SettingsSync {
    /// The settings that follow the reader from device to device. The last book opened and
    /// the voice stay on each device: a voice may be downloaded on one and not another.
    static let keys = [
        "reader.fontSize", "reader.furigana", "reader.vertical", "reader.readAloud",
        "focus.wordsPerMinute", "focus.phraseLength", "search.sort",
    ]

    private static let syncPrefix = "settings."
    /// When each setting was last changed on this device, or taken from another.
    private static let modifiedKey = "settingsSync.modified"
    /// The time given to a setting chosen before syncing began: older than any change made
    /// since, newer than no setting at all.
    static let beforeSyncing = Date(timeIntervalSince1970: 0)

    private let defaults: UserDefaults
    private let sync: any KeyValueSync
    private let now: () -> Date
    /// The settings as last seen, to tell which ones a change in the defaults touched.
    private var known: [String: Any] = [:]
    private var modified: [String: Date]
    private var observer: (any NSObjectProtocol)?

    init(defaults: UserDefaults, sync: any KeyValueSync, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.sync = sync
        self.now = now
        modified = defaults.dictionary(forKey: Self.modifiedKey) as? [String: Date] ?? [:]
        for key in Self.keys {
            guard let value = defaults.object(forKey: key) else { continue }
            known[key] = value
            if modified[key] == nil { modified[key] = Self.beforeSyncing }
        }

        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: defaults, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteLocalChanges() }
        }
        sync.onExternalChange = { [weak self] in self?.merge() }
        merge()
    }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// Sends up any setting changed on this device since it was last seen.
    func noteLocalChanges() {
        var changed = false
        for key in Self.keys {
            let value = defaults.object(forKey: key)
            guard let value, !Self.same(value, known[key]) else { continue }
            known[key] = value
            modified[key] = now()
            upload(key, value: value)
            changed = true
        }
        if changed { saveModified() }
    }

    /// Takes in settings changed more recently on another device, and sends up those
    /// changed more recently here.
    func merge() {
        let remote = sync.allRecords()
        var changed = false
        for key in Self.keys {
            let theirs = remote[Self.syncPrefix + key].flatMap(Self.decode)
            let ours = modified[key]
            // Two devices may have chosen differently before syncing began. The one that reached
            // the store stands, or they would stay different.
            let isTie = theirs.map { $0.modified == ours && !Self.same($0.value, known[key]) } ?? false
            if let theirs, isTie || theirs.modified > (ours ?? .distantPast) {
                // Noted as known first, so writing it is not taken for a change made here.
                known[key] = theirs.value
                modified[key] = theirs.modified
                defaults.set(theirs.value, forKey: key)
                changed = true
            } else if let ours, ours > (theirs?.modified ?? .distantPast), let value = known[key] {
                upload(key, value: value)
            }
        }
        if changed { saveModified() }
    }

    /// Sends a setting up unless the store already holds a newer change from another device,
    /// which the next merge brings in.
    private func upload(_ key: String, value: Any) {
        let theirs = sync.allRecords()[Self.syncPrefix + key].flatMap(Self.decode)
        guard let date = modified[key], date > (theirs?.modified ?? .distantPast),
              let data = try? PropertyListSerialization.data(
                fromPropertyList: ["value": value, "modified": date], format: .binary, options: 0)
        else { return }
        sync.set(data, forKey: Self.syncPrefix + key)
    }

    private func saveModified() {
        defaults.set(modified, forKey: Self.modifiedKey)
    }

    private static func decode(_ data: Data) -> (value: Any, modified: Date)? {
        guard let record = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let value = record["value"], let modified = record["modified"] as? Date
        else { return nil }
        return (value, modified)
    }

    private static func same(_ a: Any, _ b: Any?) -> Bool {
        guard let b else { return false }
        return (a as? NSObject)?.isEqual(b) == true
    }
}
