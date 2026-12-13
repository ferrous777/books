import Foundation

/// How search results are ordered.
enum CatalogSort: String, CaseIterable, Identifiable, Sendable {
    /// Open Library's own ranking for the words typed.
    case relevance
    /// Most people have it on their Open Library reading log.
    case mostRead
    /// Most people want to read it.
    case mostWanted
    case topRated
    /// Most editions published: a sign of a lasting classic.
    case mostEditions
    case oldest
    case newest
    case title

    var id: String { rawValue }

    var label: String {
        switch self {
        case .relevance: "Best match"
        case .mostRead: "Most read"
        case .mostWanted: "Most wanted"
        case .topRated: "Top rated"
        case .mostEditions: "Most editions"
        case .oldest: "Oldest first"
        case .newest: "Newest first"
        case .title: "Title A–Z"
        }
    }

    /// Open Library's `sort` value; nil keeps its relevance ranking.
    var parameter: String? {
        switch self {
        case .relevance: nil
        case .mostRead: "readinglog"
        case .mostWanted: "want_to_read"
        case .topRated: "rating"
        case .mostEditions: "editions"
        case .oldest: "old"
        case .newest: "new"
        case .title: "title"
        }
    }
}

/// A span of first-publication years, such as the 1800s or the 1890s.
struct Era: Hashable, Sendable {
    let start: Int
    let end: Int

    static func century(containing year: Int) -> Era {
        let start = Int((Double(year) / 100).rounded(.down)) * 100
        return Era(start: start, end: start + 99)
    }

    static func decade(containing year: Int) -> Era {
        let start = Int((Double(year) / 10).rounded(.down)) * 10
        return Era(start: start, end: start + 9)
    }

    var isCentury: Bool { end - start == 99 }

    var label: String {
        if start < 0 { return "Before \(end + 1)" }
        return "\(start)s"
    }

    func contains(_ year: Int) -> Bool { (start...end).contains(year) }
}

/// One way of narrowing a search. Each filter is a field clause in Open Library's query.
enum CatalogFilter: Hashable, Sendable {
    case subject(String)
    case author(String)
    /// A three-letter MARC language code, such as `eng` or `fre`.
    case language(String)
    case era(Era)

    var kind: CatalogFacet.Kind {
        switch self {
        case .subject: .subject
        case .author: .author
        case .language: .language
        case .era: .era
        }
    }

    var label: String {
        switch self {
        case .subject(let subject): subject
        case .author(let author): author
        case .language(let code): Language.name(for: code)
        case .era(let era): era.label
        }
    }

    /// The clause for Open Library's `q` parameter.
    var clause: String {
        switch self {
        case .subject(let subject): "subject:\(Self.quoted(subject))"
        case .author(let author): "author:\(Self.quoted(author))"
        case .language(let code): "language:\(code)"
        case .era(let era): "first_publish_year:[\(era.start) TO \(era.end)]"
        }
    }

    /// A phrase in double quotes, with characters that would end or break it removed.
    static func quoted(_ value: String) -> String {
        let cleaned = value
            .replacingOccurrences(of: "\\", with: " ")
            .replacingOccurrences(of: "\"", with: " ")
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
        return "\"\(cleaned)\""
    }
}

/// A filter in the search, either required or excluded.
struct AppliedFilter: Hashable, Identifiable, Sendable {
    var filter: CatalogFilter
    /// True to leave out books that match, rather than keep only them.
    var isExcluded = false

    var id: Self { self }

    var clause: String { (isExcluded ? "-" : "") + filter.clause }
}

/// Everything that makes up one search.
struct CatalogQuery: Hashable, Sendable {
    var text = ""
    var filters: [AppliedFilter] = []
    var sort: CatalogSort = .relevance
    /// Starts at 1.
    var page = 1
    /// Where a search over several catalogs has got to in each, from the page before.
    /// `nil` for a first page, and for a catalog that pages by number alone.
    var cursor: CatalogCursor?
    static let pageSize = 50

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The order actually used. With no words typed there's nothing to match, so best match
    /// falls back to most read.
    var effectiveSort: CatalogSort {
        sort == .relevance && trimmedText.isEmpty ? .mostRead : sort
    }

    /// True when the search is for Japanese books: typed in kana or kanji, or narrowed to
    /// Japanese. Aozora Bunko's results then come first.
    var prefersJapanese: Bool {
        trimmedText.unicodeScalars.contains { JapaneseText.isJapanese($0) }
            || filters.contains { $0.filter == .language("jpn") && !$0.isExcluded }
    }

    /// True when another page may hold more results.
    func hasMore(total: Int) -> Bool { page * Self.pageSize < total }

    /// True when there is something to search for: words, or at least one kept filter.
    var isRunnable: Bool { !trimmedText.isEmpty || filters.contains { !$0.isExcluded } }

    /// Open Library's `q`: the words typed, then each filter, limited to public-domain books.
    var q: String {
        ([trimmedText].filter { !$0.isEmpty } + filters.map(\.clause) + ["ebook_access:public"])
            .joined(separator: " ")
    }

    var url: URL {
        var components = URLComponents(string: "https://openlibrary.org/search.json")!
        var items = [
            URLQueryItem(name: "q", value: q),
            URLQueryItem(name: "fields", value: Self.fields),
            URLQueryItem(name: "limit", value: String(Self.pageSize)),
            URLQueryItem(name: "page", value: String(page))
        ]
        if let sort = effectiveSort.parameter {
            items.append(URLQueryItem(name: "sort", value: sort))
        }
        components.queryItems = items
        return components.url!
    }

    static let fields = [
        "key", "title", "author_name", "first_publish_year", "ia", "ebook_access", "id_project_gutenberg", "cover_i",
        "subject", "language", "readinglog_count", "want_to_read_count", "ratings_average", "ratings_count", "edition_count"
    ].joined(separator: ",")

    func adding(_ filter: CatalogFilter, excluded: Bool = false) -> CatalogQuery {
        var query = self
        query.filters.removeAll { $0.filter == filter }
        // A narrower era replaces the wider one it sits in.
        if case .era(let era) = filter {
            query.filters.removeAll {
                if case .era(let other) = $0.filter { return other.start <= era.start && era.end <= other.end }
                return false
            }
        }
        query.filters.append(AppliedFilter(filter: filter, isExcluded: excluded))
        query.page = 1
        return query
    }

    func removing(_ filter: AppliedFilter) -> CatalogQuery {
        var query = self
        query.filters.removeAll { $0 == filter }
        query.page = 1
        return query
    }
}

/// One page of results.
struct CatalogPage: Sendable {
    /// Books on this page that are public domain and have text to download.
    var entries: [CatalogEntry]
    /// How many works match the search in all, before downloadable text is checked.
    var total: Int
    /// A catalog that could not be reached, when the results are from the others alone,
    /// or when the page stops short of what that catalog was to give next.
    var missing: CatalogSource?
    /// Whether another page may hold more. `nil` leaves it to the total and the page number.
    var hasMore: Bool?
    /// To ask for the next page with, where the catalog keeps its place this way.
    var cursor: CatalogCursor?
}

/// How far a search over Open Library and Aozora Bunko has got in each. The two are
/// merged a page at a time, so the next page starts where each was left, not at a page
/// number of the whole.
struct CatalogCursor: Hashable, Sendable {
    /// The page of the web catalog being shown from, and how many of its books are shown.
    var webPage = 1
    var webShown = 0
    var webTotal = 0
    /// True once the web catalog has no more, or was unreachable when the search began.
    var webDone = false
    /// How many of Aozora Bunko's matches are shown.
    var aozoraShown = 0
    var aozoraTotal = 0
    var aozoraDone = false

    var hasMore: Bool { !webDone || !aozoraDone }
}

/// The catalogs the app searches.
enum CatalogSource: Equatable, Sendable {
    case openLibrary
    case aozora
}

/// A value the results can be narrowed by, with how many of the loaded results have it.
struct CatalogFacet: Hashable, Identifiable, Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case subject, author, language, era

        var title: String {
            switch self {
            case .subject: "Subject"
            case .author: "Author"
            case .language: "Language"
            case .era: "First published"
            }
        }
    }

    let filter: CatalogFilter
    let count: Int

    var id: CatalogFilter { filter }
    var kind: Kind { filter.kind }

    /// Ways to narrow `entries`, most common first, leaving out filters already applied and
    /// values every result shares, since choosing those would change nothing.
    static func facets(for entries: [CatalogEntry], applied: [AppliedFilter], limit: Int = 8) -> [Kind: [CatalogFacet]] {
        let used = Set(applied.map(\.filter))
        var result: [Kind: [CatalogFacet]] = [:]

        func top(_ counts: [CatalogFilter: Int], minimum: Int = 2) -> [CatalogFacet] {
            counts
                .filter { !used.contains($0.key) && $0.value >= minimum && $0.value < entries.count }
                .map { CatalogFacet(filter: $0.key, count: $0.value) }
                .sorted { ($0.count, $1.filter.label) > ($1.count, $0.filter.label) }
                .prefix(limit)
                .map { $0 }
        }

        // Subjects: case and trailing punctuation vary between records, so they are merged,
        // keeping the spelling seen most often.
        var subjectCounts: [String: Int] = [:]
        var spellings: [String: [String: Int]] = [:]
        for entry in entries {
            var seen = Set<String>()
            for subject in entry.subjects {
                guard let name = Subject.cleaned(subject) else { continue }
                let key = name.lowercased()
                guard seen.insert(key).inserted else { continue }
                subjectCounts[key, default: 0] += 1
                spellings[key, default: [:]][name, default: 0] += 1
            }
        }
        var subjects: [CatalogFilter: Int] = [:]
        for (key, count) in subjectCounts {
            let spelling = spellings[key]?.max { ($0.value, $1.key) < ($1.value, $0.key) }?.key ?? key
            subjects[.subject(spelling)] = count
        }
        result[.subject] = top(subjects)

        var authors: [CatalogFilter: Int] = [:]
        for entry in entries {
            for author in Set(entry.authors) where !author.isEmpty {
                authors[.author(author), default: 0] += 1
            }
        }
        result[.author] = top(authors)

        var languages: [CatalogFilter: Int] = [:]
        for entry in entries {
            for code in Set(entry.languages) {
                languages[.language(code), default: 0] += 1
            }
        }
        result[.language] = top(languages, minimum: 1)

        // Periods: centuries, or decades once a century is chosen.
        let chosenCentury = applied.lazy.compactMap { applied -> Era? in
            if case .era(let era) = applied.filter, era.isCentury, !applied.isExcluded { return era }
            return nil
        }.first
        var eras: [CatalogFilter: Int] = [:]
        for entry in entries {
            guard let year = entry.year else { continue }
            let era = chosenCentury != nil ? Era.decade(containing: year) : Era.century(containing: year)
            eras[.era(era), default: 0] += 1
        }
        result[.era] = top(eras, minimum: 1).sorted {
            if case .era(let a) = $0.filter, case .era(let b) = $1.filter { return a.start < b.start }
            return false
        }

        return result
    }
}

/// Subject names as Open Library records them, which include library bookkeeping.
enum Subject {
    /// Tags that describe the record or how it can be borrowed, not what the book is about.
    static let bookkeeping: Set<String> = [
        "accessible book", "protected daisy", "in library", "lending library", "large type books",
        "open library staff picks", "internet archive wishlist", "overdrive", "long now manual for civilization",
        "reading level-grade 7", "reading level-grade 8", "reading level-grade 9", "reading level-grade 10",
        "reading level-grade 11", "reading level-grade 12"
    ]

    /// The subject tidied for display, or nil when it is bookkeeping or a tag code.
    static func cleaned(_ subject: String) -> String? {
        var name = subject.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        while let last = name.last, ".;,".contains(last) { name.removeLast() }
        guard name.count >= 3, name.count <= 60 else { return nil }
        // Tags such as "nyt:combined-print-and-e-book-fiction=2015-01-18".
        guard !name.contains("="), !name.lowercased().hasPrefix("nyt:") else { return nil }
        guard !bookkeeping.contains(name.lowercased()) else { return nil }
        return name
    }
}

/// Names for Open Library's three-letter MARC language codes.
enum Language {
    static let names: [String: String] = [
        "eng": "English", "fre": "French", "ger": "German", "spa": "Spanish", "ita": "Italian",
        "por": "Portuguese", "dut": "Dutch", "rus": "Russian", "jpn": "Japanese", "chi": "Chinese",
        "lat": "Latin", "grc": "Ancient Greek", "gre": "Greek", "swe": "Swedish", "dan": "Danish",
        "nor": "Norwegian", "fin": "Finnish", "pol": "Polish", "cze": "Czech", "hun": "Hungarian",
        "heb": "Hebrew", "ara": "Arabic", "kor": "Korean", "wel": "Welsh", "gle": "Irish",
        "ice": "Icelandic", "esp": "Esperanto", "yid": "Yiddish", "tur": "Turkish", "per": "Persian",
        "san": "Sanskrit", "hin": "Hindi", "mul": "Multiple languages", "und": "Unknown language"
    ]

    static func name(for code: String) -> String {
        names[code] ?? Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}
