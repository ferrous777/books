import SwiftUI
import SwiftUIKit

/// Library beside the reader on iPad; library, then reader, on iPhone.
struct RootView: View {
    @Environment(LibraryStore.self) private var library
    @SceneStorage("openBook") private var openBookID: String?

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
    }
}
