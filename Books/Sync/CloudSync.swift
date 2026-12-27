import Foundation

/// One thing kept in iCloud: a book's text, a device's reading statistics, a training
/// session, a sentence's lesson. Small things go in `data`; files, such as a book's text,
/// go in `files`, by name.
struct CloudPayload {
    /// When it last changed, for deciding which of two copies is newer.
    var modified: Date
    var data: Data?
    var files: [String: URL] = [:]
}

/// A store whose contents sync through iCloud. Each kind of thing has one participant on
/// a device, which says what it holds and takes in what arrives from other devices.
@MainActor
protocol CloudParticipant: AnyObject {
    /// The keys of everything it holds, to send up when syncing begins on a device.
    func cloudKeys() -> [String]
    /// What it holds under a key, or `nil` if it no longer holds anything there.
    func cloudPayload(forKey key: String) -> CloudPayload?
    /// Something arrived from another device. Files must be read before returning: they are
    /// removed afterwards. The participant keeps whichever copy is newer.
    func received(_ payload: CloudPayload, forKey key: String)
    /// Another device removed what was under a key.
    func removed(key: String)
}

/// Sends changes to the user's other devices and brings theirs in.
@MainActor
protocol CloudSync: AnyObject, Sendable {
    /// Adds a participant for a kind of thing. `kind` has no dots in it.
    func register(_ participant: any CloudParticipant, kind: String)
    /// Something under a key changed here: send it up.
    func changed(kind: String, key: String)
    /// Something under a key was removed here: remove it everywhere.
    func deleted(kind: String, key: String)
}

/// A sync that goes nowhere, for stores made without one.
@MainActor
final class NoCloudSync: CloudSync {
    func register(_ participant: any CloudParticipant, kind: String) {}
    func changed(kind: String, key: String) {}
    func deleted(kind: String, key: String) {}
}

/// iCloud kept in memory, for tests. Each `LocalCloud` is a device; devices made on the
/// same `Server` share an account, and hear of each other's changes at once.
@MainActor
final class LocalCloud: CloudSync {
    @MainActor
    final class Server {
        fileprivate(set) var records: [String: CloudPayload] = [:]
        fileprivate var devices: [WeakDevice] = []
        /// Files the server keeps its own copies of, as iCloud does.
        fileprivate let folder = URL.temporaryDirectory.appending(path: "LocalCloud-\(UUID().uuidString)")

        init() {}

        func record(kind: String, key: String) -> CloudPayload? {
            records["\(kind).\(key)"]
        }
    }

    fileprivate struct WeakDevice {
        weak var device: LocalCloud?
    }

    let server: Server
    private var participants: [String: any CloudParticipant] = [:]

    init(server: Server) {
        self.server = server
        server.devices.append(WeakDevice(device: self))
    }

    func register(_ participant: any CloudParticipant, kind: String) {
        participants[kind] = participant
        // A device joining the account gets what is there, then sends up what it has.
        for (name, payload) in server.records where name.hasPrefix(kind + ".") {
            participant.received(payload, forKey: String(name.dropFirst(kind.count + 1)))
        }
        for key in participant.cloudKeys() {
            changed(kind: kind, key: key)
        }
    }

    func changed(kind: String, key: String) {
        guard var payload = participants[kind]?.cloudPayload(forKey: key) else { return }
        // The server's copy of each file, so a device removing its own leaves the record whole.
        try? FileManager.default.createDirectory(at: server.folder, withIntermediateDirectories: true)
        for (name, url) in payload.files {
            let copy = server.folder.appending(path: UUID().uuidString)
            if (try? FileManager.default.copyItem(at: url, to: copy)) != nil {
                payload.files[name] = copy
            } else {
                payload.files[name] = nil
            }
        }
        server.records["\(kind).\(key)"] = payload
        for other in otherDevices() {
            other.participants[kind]?.received(payload, forKey: key)
        }
    }

    func deleted(kind: String, key: String) {
        server.records["\(kind).\(key)"] = nil
        for other in otherDevices() {
            other.participants[kind]?.removed(key: key)
        }
    }

    private func otherDevices() -> [LocalCloud] {
        server.devices.compactMap(\.device).filter { $0 !== self }
    }
}
