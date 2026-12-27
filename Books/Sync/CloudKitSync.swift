import CloudKit
import Foundation
import os

/// Syncs through the private CloudKit database of the Apple Account signed in on the
/// device: books' text from the reader's own files, reading statistics, training
/// sessions and lessons. No sign-in of its own; without an iCloud account it does nothing,
/// and everything stays on the device. Nor does it under an account that is not the library's
/// own (`LibraryOwner`).
///
/// Everything is an `Item` record in one zone, named `kind.key`, with a `modified` date, a
/// `data` field and a `file_<name>` asset for each file. Field names may only have letters,
/// digits and underscores: CloudKit throws, and the app stops, on any other character.
@MainActor
final class CloudKitSync: CloudSync, CKSyncEngineDelegate {
    static let containerIdentifier = "iCloud.com.psion.books"
    private static let recordType = "Item"
    static let filePrefix = "file_"
    private let zoneID = CKRecordZone.ID(zoneName: "Books")
    private let logger = Logger(subsystem: "com.psion.books", category: "CloudKitSync")

    private let owner: LibraryOwner
    private let folder: URL
    /// Running only while the library's own account is signed in.
    private var engine: CKSyncEngine?
    /// Changes made while no engine is running, by record name: true for a removal.
    private(set) var waiting: [String: Bool]
    private var participants: [String: any CloudParticipant] = [:]
    /// The server's fields of each record last seen, so a save changes that record rather
    /// than clashing with it.
    private var systemFields: [String: Data]

    init(owner: LibraryOwner, folder: URL = URL.applicationSupportDirectory.appending(path: "CloudSync")) {
        self.owner = owner
        self.folder = folder
        waiting = (try? Data(contentsOf: folder.appending(path: "waiting.plist")))
            .flatMap { try? PropertyListDecoder().decode([String: Bool].self, from: $0) } ?? [:]
        systemFields = (try? Data(contentsOf: folder.appending(path: "systemFields.plist")))
            .flatMap { try? PropertyListDecoder().decode([String: Data].self, from: $0) } ?? [:]
    }

    /// Starts syncing. Called once every store has registered, so nothing that arrives
    /// finds no one to take it.
    func start() {
        owner.onChange { [weak self] in self?.followOwner() }
        followOwner()
    }

    private func followOwner() {
        if let account = owner.syncingAccount {
            if engine == nil { startEngine(for: account) }
        } else {
            stopEngine()
        }
    }

    /// Stops syncing. What was still to be sent waits for the engine that comes next.
    private func stopEngine() {
        guard let engine else { return }
        self.engine = nil
        for change in engine.state.pendingRecordZoneChanges {
            switch change {
            case .saveRecord(let id): waiting[id.recordName] = false
            case .deleteRecord(let id): waiting[id.recordName] = true
            @unknown default: break
            }
        }
        saveWaiting()
        // Not waited for: this may be running inside one of the engine's own events.
        Task { await engine.cancelOperations() }
    }

    /// What is saved about the server is one account's. Handed to another, the library
    /// starts afresh there.
    private func forgetOtherAccounts(than account: String) {
        let file = folder.appending(path: "account")
        if let last = try? String(contentsOf: file, encoding: .utf8), last == account { return }
        forgetServer()
        waiting = [:]
        saveWaiting()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? account.write(to: file, atomically: true, encoding: .utf8)
    }

    private func forgetServer() {
        try? FileManager.default.removeItem(at: stateURL)
        systemFields = [:]
        saveSystemFields()
    }

    private func startEngine(for account: String) {
        forgetOtherAccounts(than: account)
        let container = CKContainer(identifier: Self.containerIdentifier)
        let saved = (try? Data(contentsOf: stateURL))
            .flatMap { try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: $0) }
        let engine = CKSyncEngine(CKSyncEngine.Configuration(
            database: container.privateCloudDatabase, stateSerialization: saved, delegate: self))
        self.engine = engine
        if saved == nil {
            // The first sync on this device: make the zone, and send up all there is.
            engine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            queueEverything()
        }
        engine.state.add(pendingRecordZoneChanges: waiting.map { name, isRemoval in
            let id = CKRecord.ID(recordName: name, zoneID: zoneID)
            return isRemoval ? .deleteRecord(id) : .saveRecord(id)
        })
        waiting = [:]
        saveWaiting()
    }

    // MARK: - CloudSync

    func register(_ participant: any CloudParticipant, kind: String) {
        participants[kind] = participant
    }

    func changed(kind: String, key: String) {
        queue(recordID(kind: kind, key: key), isRemoval: false)
    }

    func deleted(kind: String, key: String) {
        queue(recordID(kind: kind, key: key), isRemoval: true)
    }

    private func queue(_ id: CKRecord.ID, isRemoval: Bool) {
        if let engine {
            engine.state.add(pendingRecordZoneChanges: [isRemoval ? .deleteRecord(id) : .saveRecord(id)])
        } else {
            waiting[id.recordName] = isRemoval
            saveWaiting()
        }
    }

    // MARK: - CKSyncEngineDelegate

    func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        // One that was stopped has nothing more to say about this library.
        guard syncEngine === engine else { return }
        switch event {
        case .stateUpdate(let update):
            save(update.stateSerialization)
        case .accountChange(let change):
            switch change.changeType {
            case .signIn(let user):
                // The engine says so when it first starts, too.
                guard user.recordName == owner.syncingAccount else {
                    stopEngine()
                    owner.accountMayHaveChanged()
                    break
                }
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                queueEverything()
            case .signOut, .switchAccounts:
                // The engine has dropped what it held. It starts afresh, with everything
                // here, if the library's own account comes back.
                stopEngine()
                forgetServer()
                owner.accountMayHaveChanged()
            @unknown default:
                break
            }
        case .fetchedDatabaseChanges(let changes):
            if let deletion = changes.deletions.first(where: { $0.zoneID == zoneID }) {
                systemFields = [:]
                saveSystemFields()
                guard Self.sendsEverythingAgain(after: deletion.reason) else { break }
                syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
                queueEverything()
            }
        case .fetchedRecordZoneChanges(let changes):
            for modification in changes.modifications {
                take(modification.record)
            }
            for deletion in changes.deletions {
                systemFields[deletion.recordID.recordName] = nil
                guard let (kind, key) = Self.parse(deletion.recordID.recordName) else { continue }
                participants[kind]?.removed(key: key)
            }
            saveSystemFields()
        case .sentRecordZoneChanges(let sent):
            for record in sent.savedRecords {
                remember(record)
            }
            for id in sent.deletedRecordIDs {
                systemFields[id.recordName] = nil
            }
            for failure in sent.failedRecordSaves {
                handle(failure, syncEngine: syncEngine)
            }
            saveSystemFields()
        default:
            break
        }
    }

    func nextRecordZoneChangeBatch(
        _ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine
    ) async -> CKSyncEngine.RecordZoneChangeBatch? {
        guard syncEngine === engine else { return nil }
        let pending = syncEngine.state.pendingRecordZoneChanges.filter { context.options.scope.contains($0) }
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { id in
            if let record = await self.record(for: id) { return record }
            // Nothing is held there any more. The engine keeps a change until it is told
            // to drop it, and would ask for this one again every time.
            syncEngine.state.remove(pendingRecordZoneChanges: [.saveRecord(id)])
            return nil
        }
    }

    // MARK: - Records

    private func recordID(kind: String, key: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(kind).\(key)", zoneID: zoneID)
    }

    /// A record name's kind and key. Keys may have dots in them; kinds do not.
    private static func parse(_ recordName: String) -> (kind: String, key: String)? {
        guard let dot = recordName.firstIndex(of: ".") else { return nil }
        return (String(recordName[..<dot]), String(recordName[recordName.index(after: dot)...]))
    }

    /// The record to send up for an id, built on the server's last copy where there is one.
    /// `nil` when its participant no longer holds anything there.
    private func record(for id: CKRecord.ID) -> CKRecord? {
        guard let (kind, key) = Self.parse(id.recordName),
              let payload = participants[kind]?.cloudPayload(forKey: key) else { return nil }
        let record = systemFields[id.recordName]
            .flatMap { try? NSKeyedUnarchiver(forReadingFrom: $0) }
            .flatMap { coder -> CKRecord? in
                coder.requiresSecureCoding = true
                defer { coder.finishDecoding() }
                return CKRecord(coder: coder)
            } ?? CKRecord(recordType: Self.recordType, recordID: id)
        record["modified"] = payload.modified
        record["data"] = payload.data
        for (name, url) in payload.files {
            record[Self.filePrefix + name] = CKAsset(fileURL: url)
        }
        return record
    }

    /// Hands a record from the server to its participant.
    private func take(_ record: CKRecord) {
        remember(record)
        guard let (kind, key) = Self.parse(record.recordID.recordName),
              let modified = record["modified"] as? Date else { return }
        var files: [String: URL] = [:]
        for name in record.allKeys() where name.hasPrefix(Self.filePrefix) {
            if let url = (record[name] as? CKAsset)?.fileURL {
                files[String(name.dropFirst(Self.filePrefix.count))] = url
            }
        }
        let payload = CloudPayload(modified: modified, data: record["data"] as? Data, files: files)
        participants[kind]?.received(payload, forKey: key)
    }

    private func handle(_ failure: CKSyncEngine.Event.SentRecordZoneChanges.FailedRecordSave, syncEngine: CKSyncEngine) {
        let id = failure.record.recordID
        switch failure.error.code {
        case .serverRecordChanged:
            // Another device saved first. Take its copy in, which keeps whichever is newer,
            // and send ours again on top of it if ours is.
            if let server = failure.error.serverRecord {
                take(server)
                guard Self.isNewer(failure.record, than: server) else { break }
            }
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
        case .zoneNotFound:
            systemFields[id.recordName] = nil
            syncEngine.state.add(pendingDatabaseChanges: [.saveZone(CKRecordZone(zoneID: zoneID))])
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
        case .unknownItem:
            // The server forgot the record: save it afresh.
            systemFields[id.recordName] = nil
            syncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(id)])
        default:
            // Network trouble and the like are retried by the engine.
            logger.error("Could not save \(id.recordName, privacy: .public): \(failure.error.localizedDescription, privacy: .public)")
        }
    }

    /// Whether to send up all there is after the zone was deleted. Not when the reader erased
    /// the app's data in iCloud's settings, or reset their encrypted data: Apple asks that it
    /// not be sent back. It stays on the device, which may hold the only copy, and only what
    /// changes from then on goes up.
    static func sendsEverythingAgain(after reason: CKDatabase.DatabaseChange.Deletion.Reason) -> Bool {
        reason == .deleted
    }

    /// Whether a record turned down by the server is a later change than the server's own.
    static func isNewer(_ ours: CKRecord, than server: CKRecord) -> Bool {
        guard let ours = ours["modified"] as? Date else { return false }
        return ours > (server["modified"] as? Date ?? .distantPast)
    }

    private func queueEverything() {
        for (kind, participant) in participants {
            let ids = participant.cloudKeys().map { recordID(kind: kind, key: $0) }
            engine?.state.add(pendingRecordZoneChanges: ids.map { .saveRecord($0) })
        }
    }

    // MARK: - Saving

    private var stateURL: URL { folder.appending(path: "state.json") }

    private func remember(_ record: CKRecord) {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        systemFields[record.recordID.recordName] = coder.encodedData
    }

    private func save(_ state: CKSyncEngine.State.Serialization) {
        guard let data = try? JSONEncoder().encode(state) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: stateURL, options: .atomic)
    }

    private func saveWaiting() {
        guard let data = try? PropertyListEncoder().encode(waiting) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: "waiting.plist"), options: .atomic)
    }

    private func saveSystemFields() {
        guard let data = try? PropertyListEncoder().encode(systemFields) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: folder.appending(path: "systemFields.plist"), options: .atomic)
    }
}
