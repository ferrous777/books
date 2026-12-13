import Foundation

enum CatalogError: Error, Equatable {
    /// None of the book's sources returned readable text.
    case textUnavailable
}

/// Finds public-domain books and downloads their text.
protocol BookCatalog: Sendable {
    func search(_ query: CatalogQuery) async throws -> CatalogPage
    /// Tries each source in order and returns the first text that downloads, with its source.
    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource)
    /// As `text(from:)`, with the furigana of a source that has it.
    func content(from sources: [TextSource]) async throws -> (content: BookContent, source: TextSource)
}

extension BookCatalog {
    /// Catalogs without furigana have only text to give.
    func content(from sources: [TextSource]) async throws -> (content: BookContent, source: TextSource) {
        let (text, source) = try await text(from: sources)
        return (BookContent(text: text), source)
    }
}

/// The app's catalog: Open Library for books in every language, with text from Project
/// Gutenberg and the Internet Archive, and Aozora Bunko for Japanese books.
struct LibraryCatalog: BookCatalog {
    /// The catalog of books on the web.
    var openLibrary: any BookCatalog = OpenLibraryCatalog()
    var aozora = AozoraCatalog()

    /// Searches both and merges their results a page at a time, keeping each catalog's
    /// own place, so no page is short or empty while either has more.
    ///
    /// Sorted by date or title, the two are interleaved in that order. Otherwise the
    /// order is each catalog's own ranking, which cannot be compared: Aozora Bunko's
    /// matches come first for a search in Japanese, and the web's first for any other.
    ///
    /// When one catalog cannot be reached as the search begins, the other's results are
    /// shown with a note saying which is missing; the search fails only when neither
    /// answers. When one fails later, the page stops before the books it was to give and
    /// says so; asking for the page again carries on from the same place.
    func search(_ query: CatalogQuery) async throws -> CatalogPage {
        let isFirst = query.cursor == nil
        var cursor = query.cursor ?? CatalogCursor()
        var web = Stream()
        var japanese = Stream()
        var entries: [CatalogEntry] = []
        var missing: CatalogSource?
        var failure: (any Error)?
        let sort = query.effectiveSort
        let interleaves = sort == .oldest || sort == .newest || sort == .title
        let japaneseFirst = query.prefersJapanese

        func loadWeb() async throws {
            if web.isLoaded {
                // The page in hand is used up.
                guard cursor.webPage * CatalogQuery.pageSize < cursor.webTotal else {
                    cursor.webDone = true
                    return
                }
                cursor.webPage += 1
                cursor.webShown = 0
            }
            var paged = query.withPage(cursor.webPage)
            paged.cursor = nil
            let page = try await openLibrary.search(paged)
            cursor.webTotal = page.total
            web.entries = Array(page.entries.dropFirst(cursor.webShown))
            web.isLoaded = true
            if page.entries.isEmpty, cursor.webPage * CatalogQuery.pageSize >= page.total { cursor.webDone = true }
        }
        func loadJapanese() async throws {
            let page = try await aozora.search(query, offset: cursor.aozoraShown, limit: CatalogQuery.pageSize)
            cursor.aozoraTotal = page.total
            japanese.entries = page.entries
            japanese.isLoaded = true
            if page.entries.isEmpty { cursor.aozoraDone = true }
        }
        /// Fills a catalog's results in hand when they have run out. False when it could
        /// not be reached.
        func fill(_ source: CatalogSource) async throws -> Bool {
            do {
                switch source {
                case .openLibrary:
                    while web.entries.isEmpty, !cursor.webDone { try await loadWeb() }
                case .aozora:
                    while japanese.entries.isEmpty, !cursor.aozoraDone { try await loadJapanese() }
                }
                return true
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                failure = failure ?? error
                missing = source
                return false
            }
        }
        if isFirst {
            // Both are asked at once, and a catalog that cannot be reached is left out.
            async let webStart = Self.result { try await openLibrary.search(query.withPage(1)) }
            async let japaneseStart = Self.result { try await aozora.search(query, offset: 0, limit: CatalogQuery.pageSize) }
            let (webAnswer, japaneseAnswer) = await (webStart, japaneseStart)
            try Task.checkCancellation()
            switch webAnswer {
            case .success(let page):
                cursor.webTotal = page.total
                web = Stream(entries: page.entries, isLoaded: true)
                if page.entries.isEmpty, CatalogQuery.pageSize >= page.total { cursor.webDone = true }
            case .failure(let error):
                failure = error
                missing = .openLibrary
                cursor.webDone = true
            }
            switch japaneseAnswer {
            case .success(let page):
                cursor.aozoraTotal = page.total
                japanese = Stream(entries: page.entries, isLoaded: true)
                if page.entries.isEmpty { cursor.aozoraDone = true }
            case .failure(let error):
                if let failure { throw failure }
                failure = error
                missing = .aozora
                cursor.aozoraDone = true
            }
        }

        fillPage: while entries.count < CatalogQuery.pageSize, cursor.hasMore {
            // Which catalogs the next book may come from: both when interleaving, else
            // the preferred one until it has no more.
            let preferred: CatalogSource = japaneseFirst ? .aozora : .openLibrary
            let other: CatalogSource = japaneseFirst ? .openLibrary : .aozora
            func isDone(_ source: CatalogSource) -> Bool { source == .aozora ? cursor.aozoraDone : cursor.webDone }
            var needed = interleaves ? [preferred, other] : [isDone(preferred) ? other : preferred]
            needed.removeAll(where: isDone)
            for source in needed where !(try await fill(source)) { break fillPage }

            // A catalog with nothing in hand after filling has no more.
            func head(_ source: CatalogSource) -> CatalogEntry? {
                isDone(source) ? nil : (source == .aozora ? japanese.entries.first : web.entries.first)
            }
            let source: CatalogSource
            switch (head(preferred), head(other)) {
            case (nil, nil):
                continue
            case (.some, nil):
                source = preferred
            case (nil, .some):
                // Not interleaving, the other catalog's turn comes when the loop next asks for it.
                guard interleaves || isDone(preferred) else { continue }
                source = other
            case (.some(let first), .some(let second)):
                source = interleaves && Self.precedes(second, first, sort: sort) ? other : preferred
            }
            switch source {
            case .aozora:
                entries.append(japanese.entries.removeFirst())
                cursor.aozoraShown += 1
            case .openLibrary:
                entries.append(web.entries.removeFirst())
                cursor.webShown += 1
            }
        }

        // Known to be at its end without asking again.
        if missing != .openLibrary, web.isLoaded, web.entries.isEmpty, cursor.webPage * CatalogQuery.pageSize >= cursor.webTotal {
            cursor.webDone = true
        }
        if missing != .aozora, japanese.isLoaded, cursor.aozoraShown >= cursor.aozoraTotal {
            cursor.aozoraDone = true
        }
        return CatalogPage(
            entries: entries, total: cursor.webTotal + cursor.aozoraTotal, missing: missing,
            hasMore: cursor.hasMore, cursor: cursor)
    }

    /// A catalog's results in hand, not yet shown.
    private struct Stream {
        var entries: [CatalogEntry] = []
        var isLoaded = false
    }

    /// True when a book comes strictly before another in a sort that both catalogs can
    /// be put in. Books with no year come last.
    static func precedes(_ first: CatalogEntry, _ second: CatalogEntry, sort: CatalogSort) -> Bool {
        switch sort {
        case .oldest: (first.year ?? .max) < (second.year ?? .max)
        case .newest: (first.year ?? .min) > (second.year ?? .min)
        case .title: first.title.localizedStandardCompare(second.title) == .orderedAscending
        default: false
        }
    }

    private static func result(_ search: () async throws -> CatalogPage) async -> Result<CatalogPage, any Error> {
        do {
            return .success(try await search())
        } catch {
            return .failure(error)
        }
    }

    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource) {
        let (content, source) = try await content(from: sources)
        return (content.text, source)
    }

    func content(from sources: [TextSource]) async throws -> (content: BookContent, source: TextSource) {
        for source in sources {
            try Task.checkCancellation()
            do {
                if case .aozora(let path) = source {
                    return (try await aozora.content(path: path), source)
                }
                let (text, source) = try await openLibrary.text(from: [source])
                return (BookContent(text: text), source)
            } catch CatalogError.textUnavailable {
                continue
            }
        }
        throw CatalogError.textUnavailable
    }
}

/// Searches Open Library and downloads text from Project Gutenberg or the Internet Archive.
struct OpenLibraryCatalog: BookCatalog {
    var session: URLSession = .shared

    func search(_ query: CatalogQuery) async throws -> CatalogPage {
        let (data, response) = try await session.data(from: query.url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try Self.page(fromSearchResponse: data)
    }

    /// Reads a search response, keeping only public-domain books that have text to download.
    static func entries(fromSearchResponse data: Data) throws -> [CatalogEntry] {
        try page(fromSearchResponse: data).entries
    }

    static func page(fromSearchResponse data: Data) throws -> CatalogPage {
        struct Response: Decodable {
            struct Doc: Decodable {
                let key: String
                let title: String?
                let author_name: [String]?
                let first_publish_year: Int?
                let ia: [String]?
                let ebook_access: String?
                let id_project_gutenberg: [String]?
                let cover_i: Int?
                let subject: [String]?
                let language: [String]?
                let readinglog_count: Int?
                let ratings_average: Double?
                let ratings_count: Int?
                let edition_count: Int?
            }
            let numFound: Int?
            let docs: [Doc]
        }

        let response = try JSONDecoder().decode(Response.self, from: data)
        let entries: [CatalogEntry] = response.docs.compactMap { doc in
            guard doc.ebook_access == "public", let title = doc.title else { return nil }
            // Gutenberg's text is proofread, so it goes first; a few fallbacks are plenty.
            let sources = (doc.id_project_gutenberg ?? []).prefix(2).map(TextSource.gutenberg)
                + (doc.ia ?? []).prefix(3).map(TextSource.internetArchive)
            guard !sources.isEmpty else { return nil }
            return CatalogEntry(
                id: doc.key.replacingOccurrences(of: "/works/", with: ""),
                title: title,
                author: (doc.author_name ?? []).joined(separator: ", "),
                year: doc.first_publish_year,
                coverID: doc.cover_i,
                sources: sources,
                authors: doc.author_name ?? [],
                subjects: doc.subject ?? [],
                languages: doc.language ?? [],
                readers: doc.readinglog_count,
                averageRating: doc.ratings_average,
                ratingCount: doc.ratings_count,
                editionCount: doc.edition_count
            )
        }
        return CatalogPage(entries: entries, total: response.numFound ?? entries.count)
    }

    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource) {
        for source in sources {
            // Aozora Bunko's files are zipped and marked up: `AozoraCatalog` reads those.
            if case .aozora = source { continue }
            guard let url = source.url,
                  let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            else { continue }
            let text = BookText.prepared(raw, from: source)
            if BookText.isReadable(text) {
                return (text, source)
            }
        }
        throw CatalogError.textUnavailable
    }
}

/// Fixed books for previews and tests, so neither touches the network.
struct StubCatalog: BookCatalog {
    static let sampleText: String = {
        let paragraph = "It is a truth universally acknowledged, that a single man in possession of a good fortune, must be in want of a wife. However little known the feelings or views of such a man may be on his first entering a neighbourhood, this truth is so well fixed in the minds of the surrounding families, that he is considered the rightful property of some one or other of their daughters."
        return (1...60).map { "Paragraph \($0). \(paragraph)" }.joined(separator: "\n\n")
    }()

    var entries: [CatalogEntry] = [
        CatalogEntry(id: "OL66554W", title: "Pride and Prejudice", author: "Jane Austen", year: 1813,
                     coverID: nil, sources: [.gutenberg("1342")], authors: ["Jane Austen"],
                     subjects: ["Fiction", "Courtship", "England"], languages: ["eng"],
                     readers: 4200, averageRating: 4.2, ratingCount: 900, editionCount: 1200),
        CatalogEntry(id: "OL1168007W", title: "The Adventures of Sherlock Holmes", author: "Arthur Conan Doyle",
                     year: 1892, coverID: nil, sources: [.internetArchive("adventuresofsher00doyl")],
                     authors: ["Arthur Conan Doyle"], subjects: ["Fiction", "Detective and mystery stories"],
                     languages: ["eng"], readers: 3100, averageRating: 4.3, ratingCount: 700, editionCount: 400)
    ]
    var text = StubCatalog.sampleText
    /// Furigana that comes with the text, as with a book from Aozora Bunko.
    var ruby: [RubySpan] = []
    var failsDownloads = false
    var failsSearches = false
    /// Fails searches for this page and those after it, as when the network drops
    /// part-way through a list.
    var failingFromPage: Int?

    func search(_ query: CatalogQuery) async throws -> CatalogPage {
        guard !failsSearches else { throw URLError(.notConnectedToInternet) }
        let text = query.trimmedText
        var found = entries.filter { entry in
            (text.isEmpty || entry.title.localizedCaseInsensitiveContains(text)
                || entry.author.localizedCaseInsensitiveContains(text))
                && query.filters.allSatisfy { $0.isExcluded != Self.matches(entry, $0.filter) }
        }
        switch query.effectiveSort {
        case .oldest, .newest, .title:
            // Stable, so books that tie keep their order.
            let sort = query.effectiveSort
            found = found.enumerated().sorted { a, b in
                if LibraryCatalog.precedes(a.element, b.element, sort: sort) { return true }
                if LibraryCatalog.precedes(b.element, a.element, sort: sort) { return false }
                return a.offset < b.offset
            }.map(\.element)
        default:
            break
        }
        // A page at a time, as the web catalog answers.
        if let failingFromPage, query.page >= failingFromPage { throw URLError(.notConnectedToInternet) }
        let page = found.dropFirst((query.page - 1) * CatalogQuery.pageSize).prefix(CatalogQuery.pageSize)
        return CatalogPage(entries: Array(page), total: found.count)
    }

    static func matches(_ entry: CatalogEntry, _ filter: CatalogFilter) -> Bool {
        switch filter {
        case .subject(let subject): entry.subjects.contains { $0.caseInsensitiveCompare(subject) == .orderedSame }
        case .author(let author): entry.authors.contains(author)
        case .language(let code): entry.languages.contains(code)
        case .era(let era): entry.year.map(era.contains) ?? false
        }
    }

    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource) {
        guard !failsDownloads, let source = sources.first else { throw CatalogError.textUnavailable }
        return (text, source)
    }

    func content(from sources: [TextSource]) async throws -> (content: BookContent, source: TextSource) {
        let (text, source) = try await text(from: sources)
        return (BookContent(text: text, ruby: ruby), source)
    }
}
