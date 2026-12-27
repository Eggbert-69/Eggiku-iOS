import EggikuSourceAPI
import Foundation
import Testing
@testable import EggikuSuwayomi
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Replies copied from a throwaway Suwayomi 2.4.2373 holding one made-up comic.
private actor FakeServer: HTTPTransport {
    private(set) var asked: [String] = []
    var status = 200
    var headers: [String: String] = ["Content-Type": "application/json"]
    var override: String?
    init(status: Int = 200, headers: [String: String]? = nil, body: String? = nil) {
        self.status = status
        if let headers { self.headers = headers }
        override = body
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let question = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        asked.append(question)
        let manga = #"{"id":1,"sourceId":"0","title":"Test Comic","genre":["Long Strip"],"author":null,"artist":null,"description":null,"thumbnailUrl":"/api/v1/manga/1/thumbnail?t=5","status":"UNKNOWN","realUrl":null}"#
        let body = override ?? (question.contains("fetchSourceManga") ? #"{"data":{"fetchSourceManga":{"hasNextPage":false,"mangas":[\#(manga)]}}}"#
            : question.contains("fetchChapterPages") ? #"{"data":{"fetchChapterPages":{"pages":["/api/v1/manga/1/chapter/1/page/0","/api/v1/manga/1/chapter/1/page/1"],"chapter":{"manga":{"sourceId":"0"}}}}}"#
            : question.contains("fetchChapters") ? #"{"data":{"fetchChapters":{"chapters":[{"id":1,"name":"Chapter 1","pageCount":-1,"chapterNumber":1.0,"scanlator":null,"uploadDate":"1798388461701","realUrl":null,"sourceOrder":1},{"id":2,"name":"Chapter 2","pageCount":-1,"chapterNumber":2.5,"scanlator":null,"uploadDate":"0","realUrl":null,"sourceOrder":2}]}}}"#
            : question.contains("fetchManga") ? #"{"data":{"fetchManga":{"manga":\#(manga)}}}"#
            : #"{"data":{"sources":{"nodes":[{"id":"0","name":"Local source","lang":"localsourcelang","isNsfw":false}]}}}"#)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

private func make(_ fake: FakeServer, id: String = "0", adult: Bool = false, profile: String = "abc") -> SuwayomiSource {
    SuwayomiSource(ServerSource(id: id, name: "Local source", language: "en", isAdult: adult), server: SuwayomiServer(profile: profile, transport: fake))
}

@Test func readsAWholeSeries() async throws {
    let fake = FakeServer(), source = make(fake)
    #expect(try await SuwayomiServer(profile: "abc", transport: fake).sources().map(\.name) == ["Local source"])
    let found = try #require(try await source.search(SearchQuery(text: "Test"), page: 1).items.first)
    #expect(found.sourceID == "suwayomi.abc.0" && found.layout == .strip && found.rating == .suggestive)
    #expect(found.coverURL?.absoluteString == "eggiku-home://abc/api/v1/manga/1/thumbnail")
    #expect(try await source.series(id: "1").title == "Test Comic")
    let chapters = try await source.chapters(seriesID: "1")
    #expect(chapters.map(\.number) == ["2.5", "1"] && chapters[0].pageCount == 0 && chapters[0].publishedAt == nil)
    let pages = try await source.pages(chapterID: "1").pages
    #expect(pages.map { $0.request.url!.absoluteString } == ["eggiku-home://abc/api/v1/manga/1/chapter/1/page/0", "eggiku-home://abc/api/v1/manga/1/chapter/1/page/1"])
}

@Test func signedOutIsNotCalledMissing() async {
    // What Suwayomi really sends: a 404 that asks for a sign-in.
    let refused = make(FakeServer(status: 404, headers: ["WWW-Authenticate": "Basic"], body: "Not Found"))
    await #expect(throws: SourceError.blocked) { try await refused.chapters(seriesID: "1") }
    await #expect(throws: SourceError.notFound) { try await make(FakeServer(status: 404)).chapters(seriesID: "1") }
}

@Test func siteChecksStopInsteadOfBeingWorkedAround() async {
    let fake = FakeServer(body: #"{"data":{"fetchChapters":null},"errors":[{"message":"Failed to bypass Cloudflare"}]}"#)
    await #expect(throws: SourceError.blocked) { try await make(fake).chapters(seriesID: "1") }
    #expect(await fake.asked.count == 1)
    await #expect(throws: SourceError.blocked) { try await make(FakeServer(headers: ["Content-Type": "text/html"], body: "<html>")).chapters(seriesID: "1") }
}

@Test func titlesFromAnotherSourceAreRefused() async throws {
    await #expect(throws: SourceError.notFound) { try await make(FakeServer(), id: "9").series(id: "1") }
    await #expect(throws: SourceError.notFound) { try await make(FakeServer(), id: "9").pages(chapterID: "1") }
    #expect(try await make(FakeServer(), id: "9").popular(page: 1).items.isEmpty)
    await #expect(throws: SourceError.notFound) { try await make(FakeServer()).series(id: "1) { x } #") }
}

@Test func adultSourcesNeverReachANormalSearch() async throws {
    let fake = FakeServer()
    #expect(try await make(fake, adult: true).search(SearchQuery(text: "x"), page: 1).items.isEmpty)
    #expect(await fake.asked.isEmpty)
}

@Test func onlyThisServersPicturesAreAccepted() {
    let server = SuwayomiServer(profile: "abc", transport: FakeServer())
    for bad in ["https://other.example/a.png", "//other.example/api/v1/manga/1/thumbnail", "/api/v1/manga/../../settings", "/api/v1/manga/1/chapter/2/page/x", "/api/graphql", ""] {
        #expect(server.picture(bad) == nil, "\(bad)")
    }
    #expect(SuwayomiServer.path(of: URL(string: "eggiku-home://abc/api/graphql")!) == nil)
    #expect(SuwayomiServer.path(of: URL(string: "https://abc/api/v1/manga/1/thumbnail")!) == nil)
}

@Test func chapterNumbersAreTidied() {
    #expect([1, 10.100000381, 2.25, 3.05, 0].map(SuwayomiSource.label) == ["1", "10.1", "2.25", "3.05", "0"])
    #expect(SuwayomiSource.label(-1) == nil)
}

@Test func anUnknownSeriesIsCalledMissing() async {
    // What Suwayomi really answers for a number it doesn't know.
    let fake = FakeServer(body: #"{"data":null,"errors":[{"message":"Exception while fetching data (/fetchManga) : Collection is empty."}]}"#)
    await #expect(throws: SourceError.notFound) { try await make(fake).series(id: "99") }
}
