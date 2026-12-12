import Foundation
import Testing
@testable import Books

struct CatalogQueryTests {
    @Test func wordsAndFiltersBecomeOneQueryLimitedToPublicDomain() {
        var query = CatalogQuery(text: "  ghost  ")
        query = query.adding(.subject("Ghost stories")).adding(.language("eng")).adding(.author("M. R. James"), excluded: true)
        #expect(query.q == #"ghost subject:"Ghost stories" language:eng -author:"M. R. James" ebook_access:public"#)
    }

    @Test func quotesInValuesCannotBreakThePhrase() {
        #expect(CatalogFilter.subject(#"Say "hello"\ there"#).clause == #"subject:"Say hello there""#)
    }

    @Test func eraIsAYearRange() {
        #expect(CatalogFilter.era(Era(start: 1800, end: 1899)).clause == "first_publish_year:[1800 TO 1899]")
        #expect(Era.century(containing: 1847) == Era(start: 1800, end: 1899))
        #expect(Era.decade(containing: 1847) == Era(start: 1840, end: 1849))
        #expect(Era.century(containing: 1847).label == "1800s")
    }

    @Test func aDecadeReplacesTheCenturyItSitsIn() {
        let query = CatalogQuery(text: "x")
            .adding(.era(Era(start: 1800, end: 1899)))
            .adding(.era(Era(start: 1840, end: 1849)))
        #expect(query.filters.map(\.filter) == [.era(Era(start: 1840, end: 1849))])
    }

    @Test func addingAFilterAgainKeepsOneAndStartsAtPageOne() {
        var query = CatalogQuery(text: "x").adding(.subject("Poetry"))
        query.page = 3
        query = query.adding(.subject("Poetry"), excluded: true)
        #expect(query.filters == [AppliedFilter(filter: .subject("Poetry"), isExcluded: true)])
        #expect(query.page == 1)
    }

    @Test func sortsMapToOpenLibraryParameters() throws {
        let typed = CatalogQuery(text: "dracula", sort: .relevance)
        #expect(Self.items(typed.url)["sort"] == nil)

        let popular = CatalogQuery(text: "dracula", sort: .mostRead)
        #expect(Self.items(popular.url)["sort"] == "readinglog")
        #expect(Self.items(popular.url)["limit"] == "50")
        #expect(try #require(Self.items(popular.url)["fields"]).contains("readinglog_count"))

        #expect(CatalogSort.topRated.parameter == "rating")
        #expect(CatalogSort.mostEditions.parameter == "editions")
        #expect(CatalogSort.oldest.parameter == "old")
    }

    @Test func browsingWithoutWordsSortsByMostRead() {
        let browse = CatalogQuery().adding(.subject("Poetry"))
        #expect(browse.effectiveSort == .mostRead)
        #expect(Self.items(browse.url)["sort"] == "readinglog")
    }

    @Test func needsWordsOrAKeptFilterToRun() {
        #expect(!CatalogQuery().isRunnable)
        #expect(!CatalogQuery().adding(.subject("Poetry"), excluded: true).isRunnable)
        #expect(CatalogQuery().adding(.subject("Poetry")).isRunnable)
        #expect(CatalogQuery(text: "poe").isRunnable)
    }

    @Test func pagingStopsAtTheTotal() {
        var query = CatalogQuery(text: "x")
        #expect(query.hasMore(total: 51))
        #expect(!query.hasMore(total: 50))
        query.page = 2
        #expect(!query.hasMore(total: 100))
        #expect(query.hasMore(total: 101))
    }

    static func items(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
    }
}

struct CatalogPageTests {
    static let response = Data(#"""
    {"numFound": 1234, "docs": [
      {"key": "/works/OL1W", "title": "Dracula", "author_name": ["Bram Stoker"], "first_publish_year": 1897,
       "ebook_access": "public", "id_project_gutenberg": ["345"], "subject": ["Vampires", "Fiction"],
       "language": ["eng", "fre"], "readinglog_count": 5321, "ratings_average": 3.97, "ratings_count": 812,
       "edition_count": 1103},
      {"key": "/works/OL2W", "title": "Borrow only", "ebook_access": "borrowable", "ia": ["x"]}
    ]}
    """#.utf8)

    @Test func readsTheTotalAndPopularity() throws {
        let page = try OpenLibraryCatalog.page(fromSearchResponse: Self.response)
        #expect(page.total == 1234)
        let dracula = try #require(page.entries.first)
        #expect(page.entries.count == 1)
        #expect(dracula.authors == ["Bram Stoker"])
        #expect(dracula.subjects == ["Vampires", "Fiction"])
        #expect(dracula.languages == ["eng", "fre"])
        #expect(dracula.readers == 5321)
        #expect(dracula.averageRating == 3.97)
        #expect(dracula.ratingCount == 812)
        #expect(dracula.editionCount == 1103)
    }

    @Test func popularityLineShowsWhatIsKnown() throws {
        let dracula = try #require(try OpenLibraryCatalog.page(fromSearchResponse: Self.response).entries.first)
        let line = try #require(SearchView.popularity(of: dracula))
        #expect(line.contains("★"))
        #expect(line.contains("readers"))
        #expect(line.contains("editions"))
        let unknown = CatalogEntry(id: "x", title: "x", author: "", year: nil, coverID: nil, sources: [.gutenberg("1")])
        #expect(SearchView.popularity(of: unknown) == nil)
    }
}

struct CatalogFacetTests {
    static func book(_ id: String, subjects: [String] = [], authors: [String] = [], languages: [String] = ["eng"], year: Int? = nil) -> CatalogEntry {
        CatalogEntry(id: id, title: id, author: authors.joined(separator: ", "), year: year, coverID: nil,
                     sources: [.gutenberg(id)], authors: authors, subjects: subjects, languages: languages)
    }

    @Test func subjectsMergeSpellingsAndDropBookkeeping() {
        let books = [
            Self.book("1", subjects: ["Ghost stories", "Accessible book", "Fiction"]),
            Self.book("2", subjects: ["ghost stories.", "Protected DAISY", "Horror"]),
            Self.book("3", subjects: ["Ghost stories", "nyt:combined=2015", "Horror"]),
            Self.book("4", subjects: ["Romance", "Accessible book"])
        ]
        let subjects = CatalogFacet.facets(for: books, applied: [])[.subject] ?? []
        // "Fiction" and "Romance" appear once, too few to be worth offering.
        #expect(subjects.map(\.filter) == [.subject("Ghost stories"), .subject("Horror")])
        #expect(subjects.map(\.count) == [3, 2])
    }

    @Test func valuesEveryResultSharesAreLeftOut() {
        let books = [
            Self.book("1", subjects: ["Fiction", "Horror"]),
            Self.book("2", subjects: ["Fiction", "Horror"]),
            Self.book("3", subjects: ["Fiction", "Romance"])
        ]
        let subjects = CatalogFacet.facets(for: books, applied: [])[.subject] ?? []
        #expect(subjects.map(\.filter) == [.subject("Horror")])
        #expect(subjects.first?.count == 2)
        // Everything is in English, so English narrows nothing.
        #expect((CatalogFacet.facets(for: books, applied: [])[.language] ?? []).isEmpty)
    }

    @Test func appliedFiltersAreNotOfferedAgain() {
        let books = [
            Self.book("1", authors: ["Poe"]), Self.book("2", authors: ["Poe"]), Self.book("3", authors: ["Doyle"]),
            Self.book("4", authors: ["Doyle"]), Self.book("5", authors: ["Austen"])
        ]
        let applied = [AppliedFilter(filter: .author("Poe"), isExcluded: true)]
        let authors = CatalogFacet.facets(for: books, applied: applied)[.author] ?? []
        #expect(authors.map(\.filter) == [.author("Doyle")])
    }

    @Test func periodsAreCenturiesThenDecades() {
        let books = [Self.book("1", year: 1843), Self.book("2", year: 1847), Self.book("3", year: 1902)]
        let centuries = CatalogFacet.facets(for: books, applied: [])[.era] ?? []
        #expect(centuries.map(\.filter) == [.era(Era(start: 1800, end: 1899)), .era(Era(start: 1900, end: 1999))])

        let inCentury = [Self.book("1", year: 1843), Self.book("2", year: 1847), Self.book("3", year: 1861)]
        let applied = [AppliedFilter(filter: .era(Era(start: 1800, end: 1899)))]
        let decades = CatalogFacet.facets(for: inCentury, applied: applied)[.era] ?? []
        #expect(decades.map(\.filter) == [.era(Era(start: 1840, end: 1849)), .era(Era(start: 1860, end: 1869))])
    }

    @Test func languageCodesHaveNames() {
        #expect(Language.name(for: "fre") == "French")
        #expect(CatalogFilter.language("jpn").label == "Japanese")
    }
}

@MainActor
struct StubCatalogSearchTests {
    @Test func filtersNarrowTheStub() async throws {
        let catalog = StubCatalog()
        let all = try await catalog.search(CatalogQuery().adding(.subject("Fiction")))
        #expect(all.total == 2)
        let mysteries = try await catalog.search(CatalogQuery().adding(.subject("detective and mystery stories")))
        #expect(mysteries.entries.map(\.title) == ["The Adventures of Sherlock Holmes"])
        let notAusten = try await catalog.search(
            CatalogQuery().adding(.subject("Fiction")).adding(.author("Jane Austen"), excluded: true))
        #expect(notAusten.entries.map(\.title) == ["The Adventures of Sherlock Holmes"])
    }
}
