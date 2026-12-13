import SwiftUI
import SwiftUIKit

/// Searches the catalog for public-domain books and adds them to the library.
///
/// Searching narrows step by step: type some words (or start from a subject), then tap
/// subjects, authors, languages or periods found in the results to keep only those, or
/// long-press one to leave it out, until the list is short enough to browse. Results can be
/// ordered by best match or by popularity.
struct SearchView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme
    @Environment(\.bookCatalog) private var catalog
    @Environment(LibraryStore.self) private var library

    @State private var query = CatalogQuery()
    @State private var results: [CatalogEntry] = []
    @State private var total = 0
    @State private var phase: Phase = .idle
    @State private var isLoadingMore = false
    /// Counts searches, so only the latest one shows its results.
    @State private var latestSearch = 0
    @State private var failedDownloads: Set<String> = []
    /// A catalog that could not be reached for the results showing.
    @State private var missingSource: CatalogSource?
    /// True when the catalog went missing while more results were being loaded: trying
    /// again then carries on from where the list stopped.
    @State private var stoppedLoadingMore = false
    /// Whether the catalog has more to show, and where it has got to.
    @State private var hasMore = false
    @State private var cursor: CatalogCursor?
    @FocusState private var isQueryFocused: Bool
    @AppStorage("search.sort") private var savedSort = CatalogSort.relevance.rawValue

    private enum Phase: Equatable {
        case idle
        case searching
        case done
        case failed
    }

    /// Places to start without typing.
    static let startingSubjects = [
        "Adventure stories", "Detective and mystery stories", "Science fiction", "Ghost stories", "Fairy tales",
        "Love stories", "Poetry", "Philosophy", "History", "Travel", "Humor", "Children's stories"
    ]

    private var facets: [CatalogFacet.Kind: [CatalogFacet]] {
        CatalogFacet.facets(for: results, applied: query.filters)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // A plain field, not `.searchable`, so Done stays on screen while typing.
                    TextField("Title, author or subject", text: $query.text)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused($isQueryFocused)
                        .onSubmit { run(query.withPage(1)) }
                        .accessibilityIdentifier("search.query")
                    if !query.filters.isEmpty {
                        appliedFilters
                    }
                }

                if phase == .idle && query.filters.isEmpty {
                    startingPoints
                }

                if phase == .done || isLoadingMore || (phase == .searching && !results.isEmpty) {
                    refineSection
                    if let missingSource {
                        missingNotice(missingSource)
                    }
                    Section {
                        ForEach(results) { entry in
                            row(for: entry)
                        }
                        if hasMore {
                            moreButton
                        }
                    } header: {
                        resultsHeader
                    }
                }
            }
            .overlay(alignment: .center) { overlay.padding(.top, 80) }
            .onAppear {
                query.sort = CatalogSort(rawValue: savedSort) ?? .relevance
                isQueryFocused = true
            }
            .navigationTitle("Find a book")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    sortMenu
                }
            }
        }
    }

    // MARK: - Filters

    /// The filters in use, each removable, with a way to clear them all.
    private var appliedFilters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: theme.spacing.stack.tight) {
                ForEach(query.filters) { applied in
                    Button {
                        run(query.removing(applied))
                    } label: {
                        Label(chipText(for: applied), systemImage: "xmark")
                            .labelStyle(TrailingIconLabelStyle())
                    }
                    .buttonStyle(.kind(applied.isExcluded ? .outlined : .primary, size: .small, expandsHorizontally: false))
                    .accessibilityLabel("Remove filter \(chipText(for: applied))")
                }
                if query.filters.count > 1 {
                    Button("Clear all") {
                        var cleared = query
                        cleared.filters = []
                        run(cleared.withPage(1))
                    }
                    .buttonStyle(.kind(.secondary, size: .small, expandsHorizontally: false))
                }
            }
        }
        .accessibilityIdentifier("search.filters")
    }

    private func chipText(for applied: AppliedFilter) -> String {
        let kind = applied.filter.kind.title
        return applied.isExcluded ? "Not \(applied.filter.label)" : "\(kind): \(applied.filter.label)"
    }

    /// Subjects to start from when nothing has been searched yet.
    private var startingPoints: some View {
        Section {
            ChipFlow(spacing: theme.spacing.stack.tight) {
                ForEach(Self.startingSubjects, id: \.self) { subject in
                    Button(subject) {
                        run(query.adding(.subject(subject)))
                    }
                    .buttonStyle(.kind(.outlined, size: .small, expandsHorizontally: false))
                }
            }
            .padding(.vertical, theme.spacing.stack.tight)
        } header: {
            Text("Or start with a subject")
        } footer: {
            Text("Then narrow down by subject, author, language or period, and sort by popularity.")
        }
    }

    /// Values found in the results, to keep only (tap) or leave out (long-press).
    @ViewBuilder
    private var refineSection: some View {
        let found = facets
        let kinds = CatalogFacet.Kind.allCases.filter { !(found[$0] ?? []).isEmpty }
        if !kinds.isEmpty {
            Section {
                ForEach(kinds, id: \.self) { kind in
                    let values = found[kind] ?? []
                    VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                        Text(kind.title).textStyle(.caption, color: .secondary)
                        ChipFlow(spacing: theme.spacing.stack.tight) {
                            ForEach(values) { facet in
                                facetButton(facet)
                            }
                        }
                    }
                    .padding(.vertical, theme.spacing.stack.tight)
                }
            } header: {
                Text("Narrow down")
            }
        }
    }

    private func facetButton(_ facet: CatalogFacet) -> some View {
        Button {
            run(query.adding(facet.filter))
        } label: {
            Text("\(facet.filter.label)  \(facet.count)")
        }
        .buttonStyle(.kind(.outlined, size: .small, expandsHorizontally: false))
        .contextMenu {
            Button("Only \(facet.filter.label)", systemImage: "line.3.horizontal.decrease") {
                run(query.adding(facet.filter))
            }
            Button("Leave out \(facet.filter.label)", systemImage: "minus.circle") {
                run(query.adding(facet.filter, excluded: true))
            }
        }
        .accessibilityLabel("\(facet.filter.label), \(facet.count) of these results")
        .accessibilityHint("Keeps only these. Touch and hold to leave them out instead.")
    }

    // MARK: - Sorting

    private var sortMenu: some View {
        Menu {
            Picker("Sort by", selection: Binding(
                get: { query.effectiveSort },
                set: { sort in
                    savedSort = sort.rawValue
                    var sorted = query
                    sorted.sort = sort
                    if sorted.isRunnable { run(sorted.withPage(1)) } else { query = sorted }
                }
            )) {
                ForEach(CatalogSort.allCases) { sort in
                    Text(sort.label).tag(sort)
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityIdentifier("search.sort")
    }

    private var resultsHeader: some View {
        HStack {
            Text(total == 1 ? "1 match" : "\(total.formatted()) matches")
            Spacer()
            Text(query.effectiveSort.label)
        }
    }

    // MARK: - Results

    private func row(for entry: CatalogEntry) -> some View {
        HStack(spacing: theme.spacing.stack.regular) {
            CoverView(url: entry.coverID.flatMap { URL(string: "https://covers.openlibrary.org/b/id/\($0)-M.jpg") })
            VStack(alignment: .leading, spacing: theme.spacing.stack.tight) {
                Text(entry.title).textStyle(.bodyEmphasis)
                Text([entry.author, entry.year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }
                    .joined(separator: " · "))
                    .textStyle(.caption, color: .secondary)
                if let popularity = Self.popularity(of: entry) {
                    Text(popularity).textStyle(.caption, color: .secondary)
                }
                if let source = Self.sourceLine(for: entry) {
                    Text(source).textStyle(.caption, color: .secondary)
                }
                if failedDownloads.contains(entry.id) {
                    Text("Couldn't download this book's text.").textStyle(.caption, color: .danger)
                }
            }
            Spacer()
            addButton(for: entry)
        }
    }

    /// Where the text comes from, and for an Aozora Bunko work which spelling it is in
    /// and its author's name in Latin letters.
    nonisolated static func sourceLine(for entry: CatalogEntry) -> String? {
        guard let source = entry.sourceName else { return nil }
        let name = source == TextSource.aozora("").name ? "\(source) (青空文庫) · Japanese" : source
        return [name, entry.detail].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Says which catalog is missing from the results, with a way to ask again.
    private func missingNotice(_ source: CatalogSource) -> some View {
        Section {
            Label {
                Text(source == .aozora
                     ? "Aozora Bunko's catalogue could not be loaded, so its Japanese books are not listed."
                     : "Open Library could not be reached. These results are from Aozora Bunko alone.")
                    .textStyle(.caption, color: .secondary)
            } icon: {
                Image(systemName: "wifi.exclamationmark")
                    .foregroundStyle(theme.colors.feedback.danger.onSurface)
            }
            Button("Try again") {
                if stoppedLoadingMore {
                    Task { await loadMore() }
                } else {
                    run(query.withPage(1))
                }
            }
            .accessibilityLabel(source == .aozora ? "Try loading Aozora Bunko again" : "Try Open Library again")
        }
        .accessibilityIdentifier("search.missingSource")
    }

    /// Rating, readers and editions, as far as Open Library knows them.
    static func popularity(of entry: CatalogEntry) -> String? {
        var parts: [String] = []
        if let rating = entry.averageRating, let count = entry.ratingCount, count > 0 {
            parts.append("★ \(rating.formatted(.number.precision(.fractionLength(1))))")
        }
        if let readers = entry.readers, readers > 0 {
            parts.append("\(readers.formatted(.number.notation(.compactName))) \(readers == 1 ? "reader" : "readers")")
        }
        if let editions = entry.editionCount, editions > 1 {
            parts.append("\(editions.formatted(.number.notation(.compactName))) editions")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var moreButton: some View {
        Button {
            Task { await loadMore() }
        } label: {
            HStack {
                Spacer()
                if isLoadingMore {
                    ProgressView()
                } else {
                    Text("Show more")
                }
                Spacer()
            }
        }
        .disabled(isLoadingMore)
        .accessibilityIdentifier("search.more")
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
            EmptyView()
        case .searching where results.isEmpty:
            ProgressView("Searching")
        case .searching:
            EmptyView()
        case .failed:
            ContentUnavailableView {
                Label("Search failed", systemImage: "wifi.slash")
            } description: {
                Text("Check your connection and try again.")
            } actions: {
                Button("Try again") { run(query) }
            }
        case .done:
            if results.isEmpty {
                ContentUnavailableView {
                    Label("No books found", systemImage: "magnifyingglass")
                } description: {
                    Text(query.filters.isEmpty
                         ? "Try other words, in English or Japanese. Only public-domain books with text to download are shown."
                         : "Try removing a filter.")
                } actions: {
                    if let last = query.filters.last {
                        Button("Remove \(chipText(for: last))") { run(query.removing(last)) }
                    }
                }
            }
        }
    }

    // MARK: - Searching

    /// Searches for `newQuery` and shows its first page; earlier searches still running are ignored.
    private func run(_ newQuery: CatalogQuery) {
        var newQuery = newQuery
        newQuery.cursor = nil
        query = newQuery
        stoppedLoadingMore = false
        cursor = nil
        hasMore = false
        guard newQuery.isRunnable else {
            latestSearch += 1
            results = []
            total = 0
            missingSource = nil
            phase = .idle
            return
        }
        isQueryFocused = false
        latestSearch += 1
        let search = latestSearch
        phase = .searching
        Task {
            do {
                let page = try await catalog.search(newQuery)
                guard search == latestSearch else { return }
                results = page.entries
                total = page.total
                missingSource = page.missing
                cursor = page.cursor
                hasMore = page.hasMore ?? newQuery.hasMore(total: page.total)
                phase = .done
            } catch {
                guard search == latestSearch else { return }
                results = []
                total = 0
                missingSource = nil
                phase = .failed
            }
        }
    }

    private func loadMore() async {
        guard !isLoadingMore, phase == .done else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        let search = latestSearch
        var next = query.withPage(query.page + 1)
        next.cursor = cursor
        guard let page = try? await catalog.search(next), search == latestSearch else { return }
        let known = Set(results.map(\.id))
        results += page.entries.filter { !known.contains($0.id) }
        total = page.total
        cursor = page.cursor
        hasMore = page.hasMore ?? next.hasMore(total: page.total)
        if stoppedLoadingMore || page.missing != nil {
            // A catalog that dropped out part-way is waited for: the list stops before
            // its books and carries on from there when asked again.
            missingSource = page.missing
            stoppedLoadingMore = page.missing != nil
        }
        next.cursor = nil
        query = next
    }
}

extension CatalogQuery {
    func withPage(_ page: Int) -> CatalogQuery {
        var query = self
        query.page = page
        return query
    }
}

/// Puts a label's icon after its title, for removable filter chips.
private struct TrailingIconLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.title
            configuration.icon.imageScale(.small)
        }
    }
}

/// Lays chips out in rows, wrapping to the next row when one is full.
struct ChipFlow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}

extension EnvironmentValues {
    @Entry var bookCatalog: any BookCatalog = LibraryCatalog()
}
