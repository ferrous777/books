import Foundation

enum CatalogError: Error, Equatable {
    /// None of the book's sources returned readable text.
    case textUnavailable
}

/// Finds public-domain books and downloads their text.
protocol BookCatalog: Sendable {
    func search(_ query: String) async throws -> [CatalogEntry]
    /// Tries each source in order and returns the first text that downloads, with its source.
    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource)
}

/// Searches Open Library and downloads text from Project Gutenberg or the Internet Archive.
struct OpenLibraryCatalog: BookCatalog {
    var session: URLSession = .shared

    func search(_ query: String) async throws -> [CatalogEntry] {
        var components = URLComponents(string: "https://openlibrary.org/search.json")!
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "has_fulltext", value: "true"),
            URLQueryItem(name: "fields", value: "key,title,author_name,first_publish_year,ia,ebook_access,id_project_gutenberg,cover_i"),
            URLQueryItem(name: "limit", value: "40")
        ]
        let (data, response) = try await session.data(from: components.url!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try Self.entries(fromSearchResponse: data)
    }

    /// Reads a search response, keeping only public-domain books that have text to download.
    static func entries(fromSearchResponse data: Data) throws -> [CatalogEntry] {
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
            }
            let docs: [Doc]
        }

        return try JSONDecoder().decode(Response.self, from: data).docs.compactMap { doc in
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
                sources: sources
            )
        }
    }

    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource) {
        for source in sources {
            guard let url = source.url,
                  let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let raw = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
            else { continue }
            let text = BookText.prepared(raw, from: source)
            // A page of text or less is an error page or an empty scan, not a book.
            if text.count > 2000 {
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
                     coverID: nil, sources: [.gutenberg("1342")]),
        CatalogEntry(id: "OL1168007W", title: "The Adventures of Sherlock Holmes", author: "Arthur Conan Doyle",
                     year: 1892, coverID: nil, sources: [.internetArchive("adventuresofsher00doyl")])
    ]
    var text = StubCatalog.sampleText
    var failsDownloads = false

    func search(_ query: String) async throws -> [CatalogEntry] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return entries.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
            || $0.author.localizedCaseInsensitiveContains(query) }
    }

    func text(from sources: [TextSource]) async throws -> (text: String, source: TextSource) {
        guard !failsDownloads, let source = sources.first else { throw CatalogError.textUnavailable }
        return (text, source)
    }
}
