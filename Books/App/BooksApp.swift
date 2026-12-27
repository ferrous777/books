import CloudKit
import SpeechKit
import SpeechKitPlayback
import SwiftUI
import SwiftUIKit
import WidgetKit

@main
struct BooksApp: App {
    @State private var services = Services.make()

    var body: some Scene {
        // Each window keeps its own open book, so two books can sit side by side on iPad.
        WindowGroup {
            RootView()
                .environment(services.library)
                .environment(services.readAloud)
                .environment(services.training)
                .environment(services.marks)
                .environment(services.stats)
                .environment(services.owner)
                .environment(\.bookCatalog, services.catalog)
                .environment(\.lessonStore, services.lessons)
                // Settings that are remembered between launches: text size, furigana, vertical
                // writing, reading aloud, the last book opened.
                .defaultAppStorage(services.settings)
                .theme(.washi)
        }
    }
}

@MainActor
struct Services {
    let catalog: any BookCatalog
    let library: LibraryStore
    let readAloud: ReadAloudModel
    let training: TrainingStore
    let lessons: LessonStore
    let marks: MarkStore
    let stats: ReadingStatsStore
    /// Where the reading settings are kept.
    let settings: UserDefaults
    /// Carries the reading settings to the user's other devices.
    let settingsSync: SettingsSync
    /// Carries books' text from files, statistics, training and lessons to the user's other devices.
    let cloud: any CloudSync
    let lessonSync: LessonSync?
    /// Whose library this is. `nil` in tests, which have no iCloud.
    let owner: LibraryOwner?

    /// Tests run against fixed books and throwaway storage, never the network or iCloud.
    static func make() -> Services {
        let process = ProcessInfo.processInfo
        let underTest = process.environment["XCTestConfigurationFilePath"] != nil
        guard underTest else {
            let catalog = LibraryCatalog()
            // Long-form audio, so reading carries on while another app is in front.
            let speaker = Speaker(
                audioSession: LongFormAudioSession(),
                neuralModelIsReady: { VoiceModelStatus.neuralVoicesCanStandIn(modelIsReady: KokoroModel.shared.isReady) })
            // Nothing syncs until the account signed in is known to be the library's own.
            let owner = LibraryOwner()
            let keyValues = {
                OwnedKeyValueSync(CloudKeyValueSync(onAccountChange: { owner.accountMayHaveChanged() }), owner: owner)
            }
            let cloud = CloudKitSync(owner: owner)
            let lessonSync = LessonSync(cloud: cloud)
            let services = Services(
                catalog: catalog,
                library: LibraryStore(catalog: catalog, sync: keyValues(), cloud: cloud),
                readAloud: ReadAloudModel(speaker: speaker, session: PlaybackSession(speaker: speaker)),
                training: TrainingStore(cloud: cloud),
                lessons: lessonSync.store,
                // Its own listener on the same iCloud store as the library's.
                marks: MarkStore(sync: keyValues()),
                // The widget reads its figures from the app group's defaults, and is redrawn
                // when a stretch of reading ends.
                stats: ReadingStatsStore(
                    shared: UserDefaults(suiteName: ReadingSnapshot.appGroup), cloud: cloud,
                    hardwareID: UIDevice.current.identifierForVendor?.uuidString
                ) {
                    WidgetCenter.shared.reloadTimelines(ofKind: ReadingSnapshot.widgetKind)
                },
                settings: .standard,
                // Its own listener on the same iCloud store as the library's.
                settingsSync: SettingsSync(defaults: .standard, sync: keyValues()),
                cloud: cloud, lessonSync: lessonSync, owner: owner)
            // Every store has registered: what arrives now has somewhere to go.
            cloud.start()
            let center = NotificationCenter.default
            // These last as long as the app does, so they are never removed.
            _ = center.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { owner.accountMayHaveChanged() }
            }
            _ = center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { _ = owner.check() }
            }
            owner.check()
            return services
        }

        // Tests keep their settings in throwaway defaults too, so a test run leaves the
        // reader's own text size, furigana and the rest as they were.
        let suite = "books.testing"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let directory = URL.temporaryDirectory.appending(path: "books.testing")
        try? FileManager.default.removeItem(at: directory)
        let catalog = StubCatalog()
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        let speaker = Speaker(preferences: VoicePreferences(defaults: defaults), audioSession: LongFormAudioSession())
        return Services(
            catalog: catalog,
            library: LibraryStore(
                catalog: catalog, sync: LocalKeyValueSync(),
                defaults: defaults, directory: directory),
            readAloud: ReadAloudModel(speaker: speaker, session: PlaybackSession(speaker: speaker)),
            training: TrainingStore(defaults: defaults),
            lessons: LessonStore(directory: directory.appending(path: "StudyLessons")),
            marks: MarkStore(sync: LocalKeyValueSync(), defaults: defaults),
            stats: ReadingStatsStore(defaults: defaults),
            settings: defaults,
            settingsSync: SettingsSync(defaults: defaults, sync: LocalKeyValueSync()),
            cloud: NoCloudSync(), lessonSync: nil, owner: nil)
    }
}
