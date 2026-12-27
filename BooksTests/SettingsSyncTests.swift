import Foundation
import Testing
@testable import Books

/// Two devices on one account, each with its own defaults, sharing one store.
@MainActor
struct SettingsSyncTests {
    let sync = LocalKeyValueSync()

    private func defaults(_ name: String) -> UserDefaults {
        let suite = "books.testing.settings.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func settingsChosenBeforeSyncingEndUpTheSame() {
        let phoneDefaults = defaults("phone")
        let padDefaults = defaults("pad")
        phoneDefaults.set(24.0, forKey: "reader.fontSize")
        padDefaults.set(18.0, forKey: "reader.fontSize")
        _ = SettingsSync(defaults: phoneDefaults, sync: sync)
        _ = SettingsSync(defaults: padDefaults, sync: sync)
        // Opened again.
        _ = SettingsSync(defaults: phoneDefaults, sync: sync)
        #expect(phoneDefaults.double(forKey: "reader.fontSize") == 24)
        #expect(padDefaults.double(forKey: "reader.fontSize") == 24)
    }

    @Test func aSettingChangedOnOneDeviceReachesTheOther() {
        let phoneDefaults = defaults("phone")
        let padDefaults = defaults("pad")
        let phone = SettingsSync(defaults: phoneDefaults, sync: sync) { Date(timeIntervalSince1970: 2_000) }
        let pad = SettingsSync(defaults: padDefaults, sync: sync) { Date(timeIntervalSince1970: 1_000) }

        phoneDefaults.set(24.0, forKey: "reader.fontSize")
        phoneDefaults.set(true, forKey: "reader.vertical")
        phone.noteLocalChanges()
        pad.merge()

        #expect(padDefaults.double(forKey: "reader.fontSize") == 24)
        #expect(padDefaults.bool(forKey: "reader.vertical"))
    }

    @Test func theLaterChangeWins() {
        let phoneDefaults = defaults("phone")
        let padDefaults = defaults("pad")
        let phone = SettingsSync(defaults: phoneDefaults, sync: sync) { Date(timeIntervalSince1970: 1_000) }
        let pad = SettingsSync(defaults: padDefaults, sync: sync) { Date(timeIntervalSince1970: 2_000) }

        // The pad changed it later, though the phone's change arrives last.
        padDefaults.set(false, forKey: "reader.furigana")
        pad.noteLocalChanges()
        phoneDefaults.set(true, forKey: "reader.furigana")
        phone.noteLocalChanges()
        phone.merge()
        pad.merge()

        #expect(phoneDefaults.object(forKey: "reader.furigana") as? Bool == false)
        #expect(padDefaults.object(forKey: "reader.furigana") as? Bool == false)
    }

    @Test func settingsChosenBeforeSyncingGoUpButGiveWayToNewerOnes() {
        let oldDefaults = defaults("old")
        oldDefaults.set(30.0, forKey: "reader.fontSize")
        oldDefaults.set(450, forKey: "focus.wordsPerMinute")
        let newDefaults = defaults("new")
        let other = SettingsSync(defaults: newDefaults, sync: sync) { Date(timeIntervalSince1970: 5_000) }
        newDefaults.set(17.0, forKey: "reader.fontSize")
        other.noteLocalChanges()

        let old = SettingsSync(defaults: oldDefaults, sync: sync)
        other.merge()

        #expect(oldDefaults.double(forKey: "reader.fontSize") == 17, "a change made since syncing began wins")
        #expect(newDefaults.integer(forKey: "focus.wordsPerMinute") == 450, "a setting no one has synced goes up")
        _ = old
    }

    @Test func theLastBookOpenedStaysOnEachDevice() {
        let phoneDefaults = defaults("phone")
        let padDefaults = defaults("pad")
        let phone = SettingsSync(defaults: phoneDefaults, sync: sync)
        let pad = SettingsSync(defaults: padDefaults, sync: sync)

        phoneDefaults.set("emma", forKey: "reader.lastBook")
        phone.noteLocalChanges()
        pad.merge()

        #expect(padDefaults.string(forKey: "reader.lastBook") == nil)
    }
}
