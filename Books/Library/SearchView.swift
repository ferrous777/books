import SwiftUI
import SwiftUIKit

/// Searches the catalog for public-domain books and adds them to the library.
struct SearchView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.bookCatalog) private var catalog
    @Environment(LibraryStore.self) private var library

    @State private var query = ""
    @State private var results: [CatalogEntry] = []
    @State private var phase: Phase = .idle
    /// Counts searches, so only the latest one shows its results.
    @State private var latestSearch = 0
    @State private var failedDownloads: Set<String> = []
    @FocusState private var isQueryFocused: Bool

    private enum Phase: Equatable {
        case idle
        case searching
        case done
        case failed
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // A plain field, not `.searchable`, so Done stays on screen while typing.
                    TextField("Title or author", text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($isQueryFocused)
                        .onSubmit { Task { await search() } }
                        .accessibilityIdentifier("search.query")
                }
                Section {
                    ForEach(results) { entry in
                        row(for: entry)
                    }
                }
            }
            .overlay(alignment: .center) { overlay.padding(.top, 80) }
            .onAppear { isQueryFocused = true }
            .navigationTitle("Find a book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func row(for entry: CatalogEntry) -> some View {
        HStack(spacing: theme.spacing.stack.regular) {
            CoverView(url: entry.coverID.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg") })
            VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                Text(entry.title).textStyle(.bodyEmphasis)
                Text([entry.author, entry.year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .textStyle(.caption, color: .secondary)
                if failedDownloads.contains(entry.id) {
                    Text("Couldn't download this book's text.").textStyle(.caption, color: .danger)
                }
            }
            Spacer()
            addButton(for: entry)
        }
    }

    @ViewBuilder
    private func addButton(for entry: CatalogEntry) -> some View {
        if library.contains(entry) {
            Label("In library", systemImage: "checkmark")
                .labelStyle(.iconOnly)
                .foregroundStyle(theme.colors.feedback.success.onSurface)
        } else if library.downloading.contains(entry.id) {
            ProgressView()
                .accessibilityLabel("Downloading \(entry.title)")
        } else {
            Button("Add") {
                Task {
                    failedDownloads.remove(entry.id)
                    do {
                        try await library.add(entry)
                    } catch {
                        failedDownloads.insert(entry.id)
                    }
                }
            }
            .buttonStyle(.kind(.secondary, size: .small, expandsHorizontally: false))
            .accessibilityLabel("Add \(entry.title)")
        }
    }

    @ViewBuilder
    private var overlay: some View {
        switch phase {
        case .idle:
            ContentUnavailableView(
                "Search public-domain books", systemImage: "magnifyingglass",
                description: Text("Results come from Open Library. Text comes from Project Gutenberg or the Internet Archive."))
        case .searching:
            ProgressView("Searching")
        case .failed:
            ContentUnavailableView {
                Label("Search failed", systemImage: "wifi.slash")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { Task { await search() } }
            }
        case .done:
            if results.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }

    private func search() async {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        latestSearch += 1
        let search = latestSearch
        phase = .searching
        do {
            let found = try await catalog.search(query)
            guard search == latestSearch else { return }
            results = found
            phase = .done
        } catch {
            guard search == latestSearch else { return }
            results = []
            phase = .failed
        }
    }
}

extension EnvironmentValues {
    @Entry var bookCatalog: any BookCatalog = OpenLibraryCatalog()
}
