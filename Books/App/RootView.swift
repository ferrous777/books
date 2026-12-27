import SwiftUI
import SwiftUIKit

/// Library beside the reader on iPad; library, then reader, on iPhone.
struct RootView: View {
    @Environment(LibraryStore.self) private var library
    @SceneStorage("openBook") private var openBookID: String?
    /// The book last opened in any window. A window's own book is forgotten when the app is
    /// closed from the app switcher; this one is not, so the app opens where it was left.
    @AppStorage("reader.lastBook") private var lastBookID: String?

    var body: some View {
        NavigationSplitView {
            LibraryView(selection: $openBookID)
        } detail: {
            if let book = library.book(id: openBookID) {
                ReaderView(book: book, library: library)
                    .id(book.id)
            } else {
                ContentUnavailableView(
                    "Choose a book", systemImage: "book",
                    description: Text("Pick a book from the library to start reading."))
            }
        }
        .onAppear {
            // A book removed since, here or on another device, would leave an iPhone on an
            // empty reader instead of the library.
            let last = openBookID ?? lastBookID
            openBookID = library.book(id: last) == nil ? nil : last
        }
        // Closing a book forgets it too, so a reader who went back to the library finds the
        // library next time.
        .onChange(of: openBookID) { _, id in lastBookID = id }
    }
}
