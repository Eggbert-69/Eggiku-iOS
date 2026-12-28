import EggikuSourceAPI
import Foundation
import Testing
@testable import Eggiku

private nonisolated struct CatalogFixture: HTTPTransport {
    let bodies: [String: String]
    var status = 200

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.scheme == "https", let body = bodies[url.path],
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        else { throw SourceError.notFound }
        return (Data(body.utf8), response)
    }
}

@MainActor @Suite struct DirectSourceTests {
    @Test func atsumaruSearchToPages() async throws {
        let source = DirectSource(provider: .atsumaru, transport: CatalogFixture(bodies: [
            "/collections/manga/documents/search": #"{"hits":[{"document":{"id":"bk","title":"Book","posterMedium":"/static/cover.jpg"}},{"document":{"id":"skip","title":"Hidden","isAdult":true}}]}"#,
            "/api/manga/page": #"{"mangaPage":{"id":"bk","title":"Book"}}"#,
            "/api/manga/allChapters": #"{"chapters":[{"id":"a","number":1},{"id":"a","number":1}]}"#,
            "/api/read/chapter": #"{"readChapter":{"id":"a","pages":[{"image":"/static/1.jpg"},{"image":"2.jpg"}]}}"#,
        ]))
        let found = try await source.search(SearchQuery(text: "Book"), page: 1)
        #expect(found.items.map(\.id) == ["bk"])
        #expect(found.items.first?.coverURL?.host == "cdn.atsu.moe")
        let book = try await source.series(id: "bk")
        #expect(book.sourceID == source.id)
        let chapters = try await source.chapters(seriesID: book.id)
        #expect(chapters.map(\.id) == ["bk/a"])
        let set = try await source.pages(chapterID: "bk/a")
        #expect(set.pages.map(\.index) == [0, 1])
        #expect(set.pages.last?.request.url?.absoluteString == "https://cdn.atsu.moe/static/2.jpg")
    }

    @Test func asuraSkipsLockedChapters() async throws {
        let source = DirectSource(provider: .asuraScans, transport: CatalogFixture(bodies: [
            "/api/series": #"{"data":[{"slug":"book","title":"Book"}]}"#,
            "/api/series/book/chapters": #"{"data":[{"number":3,"is_premium":true},{"number":2,"early_access_until":"2099-01-01T00:00:00Z"},{"number":1}]}"#,
            "/api/series/book/chapters/1": #"{"data":{"is_locked":false,"chapter":{"pages":[{"url":"https://cdn.asurascans.com/page.jpg"}]}}}"#,
            "/api/series/book/chapters/2": #"{"data":{"is_locked":true}}"#,
        ]))
        let catalog = try await source.popular(page: 1)
        #expect(catalog.items.first?.id == "book")
        let chapters = try await source.chapters(seriesID: "book")
        #expect(chapters.map(\.id) == ["book/1"])
        let set = try await source.pages(chapterID: "book/1")
        #expect(set.pages.count == 1)
        await #expect(throws: SourceError.blocked) { try await source.pages(chapterID: "book/2") }
    }

    @Test func demonUsesChapterLinksAndReaderImagesOnly() async throws {
        let source = DirectSource(provider: .mangaDemon, transport: CatalogFixture(bodies: [
            "/search.php": #"<a href="/manga/Book"><li><img src="https://readermc.org/cover.webp"><div class="seach-right"><div>A &amp; B</div></div></li></a>"#,
            "/manga/Book": #"<a href="/chaptered.php?manga=7&amp;chapter=1" class="chplinks">Chapter 1</a>"#,
            "/chaptered.php": #"<img src="ad.png"><img class="imgholder" src="https://mangareadon.org/Book/1.jpg">"#,
        ]))
        let found = try await source.search(SearchQuery(text: "A & B"), page: 1)
        #expect(found.items.first?.title == "A & B")
        let chapters = try await source.chapters(seriesID: "Book")
        #expect(chapters.map(\.id) == ["7/1"])
        let pages = try await source.pages(chapterID: "7/1")
        #expect(pages.pages.count == 1)
    }

    @Test func oneMangaDirectoryAndBlockedAccess() async throws {
        let source = DirectSource(provider: .oneManga, transport: CatalogFixture(bodies: [
            "/updates": #"<div class="media-manga media"><a href="https://1manga.co/manga/book"><img alt="Book" src="https://thumb.mghcdn.com/book.jpg"></a></div>"#,
        ]))
        let latest = try await source.latest(page: 1)
        #expect(latest.items.first?.id == "book")
        let blocked = DirectSource(provider: .oneManga, transport: CatalogFixture(bodies: ["/search": ""], status: 403))
        await #expect(throws: SourceError.blocked) { try await blocked.search(SearchQuery(text: "Book"), page: 1) }
    }

    @Test func directSourcesRejectUntrustedPathsAndImages() async {
        #expect(Set(HomeProvider.allCases.map(\.sourceID)).count == 4)
        for provider in HomeProvider.allCases {
            let source = DirectSource(provider: provider, transport: CatalogFixture(bodies: [:]))
            #expect(source.image("https://example.invalid/cover.jpg") == nil)
            #expect(!source.valid("%2e%2e"))
            #expect(!source.valid("a%2Fb"))
        }
    }
}
