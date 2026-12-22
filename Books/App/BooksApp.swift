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
                .environment(\.bookCatalog, services.catalog)
                .environment(\.lessonStore, services.lessons)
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

    /// Tests run against fixed books and throwaway storage, never the network or iCloud.
    static func make() -> Services {
        let process = ProcessInfo.processInfo
        let underTest = process.environment["XCTestConfigurationFilePath"] != nil
        guard underTest else {
            let catalog = LibraryCatalog()
            // Long-form audio, so reading carries on with the screen locked.
            let speaker = Speaker(audioSession: LongFormAudioSession())
            return Services(
                catalog: catalog,
                library: LibraryStore(catalog: catalog, sync: CloudKeyValueSync()),
                readAloud: ReadAloudModel(speaker: speaker, session: PlaybackSession(speaker: speaker)),
                training: TrainingStore(),
                lessons: LessonStore(),
                // Its own listener on the same iCloud store as the library's.
                marks: MarkStore(sync: CloudKeyValueSync()),
                // The widget reads its figures from the app group's defaults, and is redrawn
                // when a stretch of reading ends.
                stats: ReadingStatsStore(shared: UserDefaults(suiteName: ReadingSnapshot.appGroup)) {
                    WidgetCenter.shared.reloadTimelines(ofKind: ReadingSnapshot.widgetKind)
                })
        }

        // Reading settings live in the standard defaults; start each test run from the defaults.
        for key in ["reader.fontSize", "reader.furigana", "reader.vertical", "focus.wordsPerMinute", "focus.phraseLength"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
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
            stats: ReadingStatsStore(defaults: defaults))
    }
}
