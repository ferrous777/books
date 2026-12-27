import CloudKit
import Foundation
import Observation

/// Which Apple Account the reader's library on this device belongs to, and whether that is
/// the one signed in. Nothing syncs under any other account, so one person's books, marks and
/// lessons never go up to another's iCloud, and theirs never come down into this library.
///
/// The library belongs to the first account it meets. Under another, everything stays on the
/// device, syncing is off, and the reader may choose to hand the library over with `adopt()`.
@MainActor
@Observable
final class LibraryOwner {
    enum State: Equatable {
        /// Not looked up yet, or iCloud could not say.
        case unknown
        case signedOut
        /// The library's own account is signed in: the only state in which anything syncs.
        case owner(String)
        case another(String)
    }

    private(set) var state = State.unknown

    /// The library's own account, while it is the one signed in.
    var syncingAccount: String? {
        if case .owner(let account) = state { account } else { nil }
    }

    var isAnothers: Bool {
        if case .another = state { true } else { false }
    }

    private static let ownerKey = "sync.owner"

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let account: @MainActor () async throws -> String?
    @ObservationIgnored private let retryDelay: Duration
    @ObservationIgnored private var listeners: [@MainActor () -> Void] = []
    /// Only the latest look-up counts.
    @ObservationIgnored private var lookUp: Task<Void, Never>?

    /// - Parameter account: The id of the account signed in, or `nil` when there is none.
    ///   Throws when iCloud cannot say, and is asked again after `retryDelay`.
    init(
        defaults: UserDefaults = .standard, retryDelay: Duration = .seconds(30),
        account: @escaping @MainActor () async throws -> String? = LibraryOwner.iCloudAccount
    ) {
        self.defaults = defaults
        self.retryDelay = retryDelay
        self.account = account
    }

    /// Calls back whenever syncing may have to start or stop.
    func onChange(_ listener: @escaping @MainActor () -> Void) {
        listeners.append(listener)
    }

    /// The account may have changed: nothing syncs until it is known to be the library's own.
    func accountMayHaveChanged() {
        set(.unknown)
        check()
    }

    /// Looks up the account signed in, trying again until iCloud can say.
    @discardableResult
    func check() -> Task<Void, Never> {
        lookUp?.cancel()
        let task = Task { [weak self, account, retryDelay] in
            while !Task.isCancelled {
                do {
                    let found = try await account()
                    if !Task.isCancelled { self?.found(found) }
                    return
                } catch {
                    try? await Task.sleep(for: retryDelay)
                }
            }
        }
        lookUp = task
        return task
    }

    /// Hands the library to the account signed in now, which it then syncs with.
    func adopt() {
        guard case .another(let account) = state else { return }
        defaults.set(account, forKey: Self.ownerKey)
        set(.owner(account))
    }

    private func found(_ account: String?) {
        guard let account else { return set(.signedOut) }
        let owner = defaults.string(forKey: Self.ownerKey)
        if owner == nil { defaults.set(account, forKey: Self.ownerKey) }
        set((owner ?? account) == account ? .owner(account) : .another(account))
    }

    private func set(_ new: State) {
        guard new != state else { return }
        state = new
        listeners.forEach { $0() }
    }

    static func iCloudAccount() async throws -> String? {
        let container = CKContainer(identifier: CloudKitSync.containerIdentifier)
        switch try await container.accountStatus() {
        case .available: return try await container.userRecordID().recordName
        case .noAccount, .restricted: return nil
        default: throw CKError(.accountTemporarilyUnavailable)
        }
    }
}

/// A key-value store that is there only while the library's own account is signed in. The
/// stores that use it keep everything on the device as well, and merge when it comes back.
@MainActor
final class OwnedKeyValueSync: KeyValueSync {
    private let base: any KeyValueSync
    private let owner: LibraryOwner
    var onExternalChange: (@MainActor () -> Void)?
    var onQuotaExceeded: (@MainActor () -> Void)?

    init(_ base: any KeyValueSync, owner: LibraryOwner) {
        self.base = base
        self.owner = owner
        base.onExternalChange = { [weak self] in self?.changed() }
        base.onQuotaExceeded = { [weak self] in self?.onQuotaExceeded?() }
        owner.onChange { [weak self] in self?.changed() }
    }

    private var isOpen: Bool { owner.syncingAccount != nil }

    private func changed() {
        if isOpen { onExternalChange?() }
    }

    func allRecords() -> [String: Data] { isOpen ? base.allRecords() : [:] }

    func set(_ data: Data, forKey key: String) {
        if isOpen { base.set(data, forKey: key) }
    }

    func remove(forKey key: String) {
        if isOpen { base.remove(forKey: key) }
    }
}
