import EggikuMangaDex
import EggikuSourceAPI
import Foundation
import Testing
@testable import Eggiku

/// One polite pass over the real MangaDex with the app's own networking: search, chapters, a page.
@Suite struct LiveTests {
    @Test func aRealChapterOpens() async throws {
        let source = MangaDexSource(transport: WebTransport())
        let popular = try await source.popular(page: 1).items
        #expect(!popular.isEmpty)
        let first = try #require(popular.first)
        let found = try await source.search(SearchQuery(text: first.title), page: 1).items
        #expect(found.contains { $0.id == first.id })
        let cover = try #require(first.coverURL)
        let coverImage = try await ImageLoader.shared.image(URLRequest(url: cover), width: 640)
        #expect(coverImage.size.width > 100)
        for series in popular.prefix(6) {
            let chapters = try await source.chapters(seriesID: series.id)
            guard let chapter = chapters.first(where: { $0.externalURL == nil && $0.pageCount > 0 }) else { continue }
            let pages = try await source.pages(chapterID: chapter.id).pages
            #expect(pages.count == chapter.pageCount)
            let page = try #require(pages.first)
            let image = try await ImageLoader.shared.image(page.request, width: 1398) { await source.reportImage($0) }
            #expect(image.size.width > 300)
            print("LIVE popular \(popular.count), chapters \(chapters.count), pages \(pages.count), page width \(Int(image.size.width))")
            return
        }
        Issue.record("No popular series had a chapter to read here")
    }
}
