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
    var failsDownloads = false

    func search(_ query: CatalogQuery) async throws -> CatalogPage {
        let text = query.trimmedText
        let found = entries.filter { entry in
            (text.isEmpty || entry.title.localizedCaseInsensitiveContains(text)
                || entry.author.localizedCaseInsensitiveContains(text))
                && query.filters.allSatisfy { $0.isExcluded != Self.matches(entry, $0.filter) }
        }
        return CatalogPage(entries: found, total: found.count)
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
}
