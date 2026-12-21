import SwiftUI
import SwiftUIKit

/// The list of books in the library. On iPad it is the sidebar beside the reader.
struct LibraryView: View {
    @Environment(\.theme) private var theme
    @Environment(LibraryStore.self) private var library
    @Environment(MarkStore.self) private var marks
    @Binding var selection: Book.ID?
    @State private var isSearching = false
    @State private var isTraining = false
    @State private var isShowingCredits = false

    var body: some View {
        List(selection: $selection) {
            if library.syncIsFull || marks.syncIsFull {
                Section {
                    Label {
                        Text("Your library and its bookmarks, highlights and notes are too big to sync with iCloud. New changes stay on this device.")
                            .textStyle(.caption, color: .secondary)
                    } icon: {
                        Image(systemName: "exclamationmark.icloud")
                            .foregroundStyle(theme.colors.feedback.danger.onSurface)
                    }
                    .accessibilityIdentifier("library.syncFull")
                }
            }
            ForEach(library.books) { book in
                BookRow(book: book)
                    .tag(book.id)
            }
            .onDelete { offsets in
                let books = library.books
                for offset in offsets {
                    if selection == books[offset].id { selection = nil }
                    library.remove(books[offset])
                    // A book's highlights, notes and bookmarks go with it.
                    marks.removeAll(in: books[offset].id)
                }
            }
        }
        .overlay {
            if library.books.isEmpty {
                ContentUnavailableView {
                    Label("No books yet", systemImage: "books.vertical")
                } description: {
                    Text("Find a public-domain book to start reading.")
                } actions: {
                    Button("Find a book") { isSearching = true }
                        .buttonStyle(.kind(.primary, expandsHorizontally: false))
                }
            }
        }
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Training", systemImage: "figure.run") { isTraining = true }
                    .keyboardShortcut("t", modifiers: .command)
            }
            ToolbarItem(placement: .topBarLeading) {
                Button("About and credits", systemImage: "info.circle") { isShowingCredits = true }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Find a book", systemImage: "plus") { isSearching = true }
                    .keyboardShortcut("f", modifiers: .command)
            }
        }
        .sheet(isPresented: $isSearching) {
            SearchView()
        }
        .sheet(isPresented: $isShowingCredits) {
            CreditsView()
        }
        .sheet(isPresented: $isTraining) {
            TrainingView(selectedBookID: selection)
        }
    }
}

private struct BookRow: View {
    @Environment(\.theme) private var theme
    let book: Book

    var body: some View {
        HStack(spacing: theme.spacing.stack.regular) {
            CoverView(url: book.coverURL)
            VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                Text(book.title).textStyle(.bodyEmphasis)
                Text(book.author).textStyle(.caption, color: .secondary)
                ProgressView(value: book.progress)
                    .tint(theme.colors.fill.primary)
                    .accessibilityLabel("Progress")
                    .accessibilityValue(Text(book.progress, format: .percent.precision(.fractionLength(0))))
            }
        }
        .padding(.vertical, theme.spacing.stack.tight)
    }
}

struct CoverView: View {
    @Environment(\.theme) private var theme
    let url: URL?

    var body: some View {
        AsyncImage(url: url) { image in
            image.resizable().scaledToFill()
        } placeholder: {
            ZStack {
                theme.colors.fill.tertiary
                Image(systemName: "book.closed")
                    .foregroundStyle(theme.colors.icon.secondary)
            }
        }
        .frame(width: 44, height: 62)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityHidden(true)
    }
}
