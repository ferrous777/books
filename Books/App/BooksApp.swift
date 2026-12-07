import SwiftUI
import SwiftUIKit

@main
struct BooksApp: App {
    @State private var services = Services.make()

    var body: some Scene {
        // Each window keeps its own open book, so two books can sit side by side on iPad.
        WindowGroup {
            RootView()
                .environment(services.library)
                .environment(\.bookCatalog, services.catalog)
                .theme(.washi)
        }
    }
}

@MainActor
struct Services {
    let catalog: any BookCatalog
    let library: LibraryStore

    /// Tests run against fixed books and throwaway storage, never the network or iCloud.
    static func make() -> Services {
        let process = ProcessInfo.processInfo
        let underTest = process.arguments.contains("-uiTesting")
            || process.environment["XCTestConfigurationFilePath"] != nil
        guard underTest else {
            let catalog = OpenLibraryCatalog()
            return Services(catalog: catalog, library: LibraryStore(catalog: catalog, sync: CloudKeyValueSync()))
        }

        // Reading settings live in the standard defaults; start each test run from the defaults.
        for key in ["reader.fontSize", "focus.wordsPerMinute", "focus.phraseLength"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
        let suite = "books.testing"
        UserDefaults.standard.removePersistentDomain(forName: suite)
        let directory = URL.temporaryDirectory.appending(path: "books.testing")
        try? FileManager.default.removeItem(at: directory)
        let catalog = StubCatalog()
        return Services(
            catalog: catalog,
            library: LibraryStore(
                catalog: catalog, sync: LocalKeyValueSync(),
                defaults: UserDefaults(suiteName: suite) ?? .standard, directory: directory))
    }
}
