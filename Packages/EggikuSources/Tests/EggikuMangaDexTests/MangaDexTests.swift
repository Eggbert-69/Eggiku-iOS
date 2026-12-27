import EggikuSourceAPI
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import EggikuMangaDex

/// Answers with made-up replies, so tests never contact MangaDex.
private actor FakeSite: HTTPTransport {
    private(set) var requests: [URLRequest] = []
    let answer: @Sendable (URLRequest) -> (Int, String, [String: String])

    init(_ answer: @escaping @Sendable (URLRequest) -> (Int, String, [String: String])) { self.answer = answer }
    init(_ body: String) { answer = { _ in (200, body, [:]) } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let (status, body, headers) = answer(request)
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

private let seriesID = "11111111-2222-3333-4444-555555555555"
private let manga = """
{"id":"\(seriesID)","type":"manga","attributes":{"title":{"ko-ro":"Jong-i Deung"},"altTitles":[{"ko":"x"},{"en":"Paper Lanterns"}],
"description":[],"originalLanguage":"ko","status":"ongoing","contentRating":"safe","tags":[{"id":"t","type":"tag","attributes":{"name":{"en":"Long Strip"}}}]},
"relationships":[{"id":"a","type":"author","attributes":{"name":"Someone"}},{"id":"b","type":"artist"},{"id":"c","type":"cover_art","attributes":{"fileName":"cover.png"}}]}
"""

private func chapter(_ id: Int, _ number: String?, volume: String? = nil, pages: Int = 10, external: String? = nil, unavailable: Bool = false) -> String {
    func q(_ text: String?) -> String { text.map { "\"\($0)\"" } ?? "null" }
    return """
    {"id":"\(id)","type":"chapter","attributes":{"volume":\(q(volume)),"chapter":\(q(number)),"title":"","translatedLanguage":"en","externalUrl":\(q(external)),
    "isUnavailable":\(unavailable),"readableAt":"2026-12-27T08:10:24+00:00","pages":\(pages)},"relationships":[{"id":"g","type":"scanlation_group","attributes":{"name":"Group","verified":false}}]}
    """
}
private func feed(_ chapters: [String], total: Int? = nil, offset: Int = 0) -> String {
    "{\"data\":[\(chapters.joined(separator: ","))],\"limit\":500,\"offset\":\(offset),\"total\":\(total ?? chapters.count)}"
}

@Test func searchReadsTitlesCoversAndSendsSafeRatings() async throws {
    let site = FakeSite("{\"data\":[\(manga)],\"limit\":30,\"offset\":0,\"total\":31}")
    let page = try await MangaDexSource(transport: site).search(SearchQuery(text: "a+b"), page: 1)
    let series = try #require(page.items.first)
    #expect(series.title == "Paper Lanterns")
    #expect(series.authors == ["Someone"])
    #expect(series.summary == nil)
    #expect(series.layout == .strip)
    #expect(series.coverURL?.absoluteString == "https://uploads.mangadex.org/covers/\(seriesID)/cover.png.512.jpg")
    #expect(page.hasMore)
    let sent = try #require(await site.requests.first)
    let address = try #require(sent.url?.absoluteString.removingPercentEncoding)
    #expect(address.contains("title=a+b"))
    #expect(sent.url!.absoluteString.contains("a%2Bb"))
    #expect(address.contains("contentRating[]=safe") && !address.contains("erotica"))
    #expect(sent.value(forHTTPHeaderField: "User-Agent") == "Eggiku/1.0")
}

@Test func chaptersAreNewestFirstWithoutMissingOnes() async throws {
    let site = FakeSite(feed([chapter(1, "2"), chapter(2, "10"), chapter(3, "9.5"), chapter(4, nil),
                              chapter(5, "11", unavailable: true), chapter(6, "12", pages: 0), chapter(7, "13", pages: 0, external: "https://example.com")]))
    let list = try await MangaDexSource(transport: site).chapters(seriesID: seriesID)
    #expect(list.map(\.number) == ["13", "10", "9.5", "2", nil])
    #expect(list[1].groups == ["Group"] && list[1].title == nil)
}

@Test func chaptersFollowVolumesWhenNumbersRestart() async throws {
    let site = FakeSite(feed([chapter(1, "1", volume: "1"), chapter(2, "2", volume: "1"), chapter(3, "1", volume: "2"), chapter(4, "2", volume: "2")]))
    let list = try await MangaDexSource(transport: site).chapters(seriesID: seriesID)
    #expect(list.map(\.id) == ["4", "3", "2", "1"])
}

@Test func longChapterListsAreReadToTheEnd() async throws {
    let site = FakeSite { request in
        let second = !request.url!.absoluteString.contains("offset=0")
        return (200, feed([chapter(second ? 1 : 2, second ? "1" : "2")], total: 2, offset: second ? 1 : 0), [:])
    }
    let list = try await MangaDexSource(transport: site).chapters(seriesID: seriesID)
    #expect(list.map(\.number) == ["2", "1"])
    #expect(await site.requests.count == 2)
}

@Test func pagesBuildBothSizes() async throws {
    let site = FakeSite("{\"baseUrl\":\"https://example.org/token\",\"chapter\":{\"hash\":\"h\",\"data\":[\"1.png\",\"2.png\"],\"dataSaver\":[\"1.jpg\",\"2.jpg\"]}}")
    let set = try await MangaDexSource(transport: site).pages(chapterID: seriesID)
    #expect(set.pages.map { $0.request.url?.absoluteString } == ["https://example.org/token/data/h/1.png", "https://example.org/token/data/h/2.png"])
    #expect(set.pages[0].smallRequest?.url?.absoluteString == "https://example.org/token/data-saver/h/1.jpg")
    #expect(set.pages[1].smallRequest?.url?.lastPathComponent == "2.jpg")
    // A short list could pair the wrong pictures, so none are used.
    let short = FakeSite("{\"baseUrl\":\"https://example.org/token\",\"chapter\":{\"hash\":\"h\",\"data\":[\"1.png\",\"2.png\"],\"dataSaver\":[\"2.jpg\"]}}")
    #expect(try await MangaDexSource(transport: short).pages(chapterID: seriesID).pages.allSatisfy { $0.smallRequest == nil })
}

@Test func rateLimitStopsFurtherRequests() async throws {
    let retry = Int(Date.now.timeIntervalSince1970) + 30
    let site = FakeSite { _ in (429, "", ["X-RateLimit-Retry-After": "\(retry)"]) }
    let source = MangaDexSource(transport: site)
    let expected = SourceError.rateLimited(retryAt: Date(timeIntervalSince1970: Double(retry)))
    await #expect(throws: expected) { try await source.series(id: seriesID) }
    await #expect(throws: expected) { try await source.series(id: seriesID) }
    #expect(await site.requests.count == 1)
}

@Test(arguments: [(404, SourceError.notFound), (403, .blocked), (503, .serverUnavailable), (400, .badResponse), (200, .badResponse)])
func failuresAreNamed(status: Int, error: SourceError) async {
    let source = MangaDexSource(transport: FakeSite { _ in (status, "<html>", [:]) })
    await #expect(throws: error) { try await source.series(id: seriesID) }
}

@Test func aShortLimitIsWaitedOutOnce() async throws {
    let retry = Date.now.timeIntervalSince1970 + 1
    let site = FakeSite { _ in
        Date.now.timeIntervalSince1970 < retry ? (429, "", ["X-RateLimit-Retry-After": "\(retry)"]) : (200, "{\"data\":\(manga)}", [:])
    }
    #expect(try await MangaDexSource(transport: site).series(id: seriesID).title == "Paper Lanterns")
    #expect(await site.requests.count == 2)
}

@Test func waitingRequestsNoticeANewLimit() async throws {
    let pacer = RequestPacer(gap: 0.3)
    try await pacer.wait(opening: false)
    let waiting = Task { try await pacer.wait(opening: false) }
    try await Task.sleep(for: .milliseconds(50))
    await pacer.block(until: .now.addingTimeInterval(60))
    await #expect(throws: SourceError.self) { try await waiting.value }
}

@Test func seriesWithoutARatingStayOutOfNormalSearches() async throws {
    let unrated = manga.replacingOccurrences(of: ",\"contentRating\":\"safe\"", with: "")
    let site = FakeSite("{\"data\":[\(unrated)],\"limit\":30,\"offset\":0,\"total\":1}")
    #expect(try await MangaDexSource(transport: site).search(SearchQuery(text: "a"), page: 1).items.isEmpty)
}

@Test func twoChapterOnesMeanVolumesRestart() {
    let list = [("1", "1", "A"), ("1", "2", "B"), ("3", nil, "B")].map { Chapter(id: $0.0 + ($0.1 ?? ""), seriesID: "s", number: $0.0, volume: $0.1, groups: [$0.2]) }
    #expect(list.restartsEachVolume)
    #expect(MangaDexSource.newestFirst(list).map(\.id) == ["3", "12", "11"])
}

@Test func manySeriesShareRequests() async throws {
    let site = FakeSite("{\"data\":[\(manga)],\"limit\":100,\"offset\":0,\"total\":1}")
    let ids = [seriesID] + (0..<149).map { _ in UUID().uuidString }
    let found = try await MangaDexSource(transport: site).series(ids: ids)
    let asked = await site.requests.compactMap(\.url).map { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems ?? [] }
    #expect(asked.map { $0.count { $0.name == "ids[]" } } == [100, 50])
    #expect(Set(asked.joined().filter { $0.name == "ids[]" }.compactMap(\.value)) == Set(ids.map { $0.lowercased() }))
    #expect(asked.allSatisfy { $0.count { $0.name == "contentRating[]" } == ContentRating.allCases.count })
    // The made-up reply names the same series twice, but it was only asked for once.
    #expect(found.map(\.id) == [seriesID])
    await #expect(throws: SourceError.notFound) { try await MangaDexSource(transport: site).series(ids: [seriesID, "../user"]) }
    #expect(await site.requests.count == 2)
}

@Test func strangeIDsAreNeverSent() async {
    let site = FakeSite("{}")
    await #expect(throws: SourceError.notFound) { try await MangaDexSource(transport: site).series(id: "../user") }
    #expect(await site.requests.isEmpty)
}

@Test func onlyVolunteerServersGetReports() async {
    let site = FakeSite("{}")
    let source = MangaDexSource(transport: site)
    await source.reportImage(ImageReport(url: URL(string: "https://uploads.mangadex.org/a")!, success: true, cached: false, bytes: 1, milliseconds: 1))
    #expect(await site.requests.isEmpty)
    await source.reportImage(ImageReport(url: URL(string: "https://node.example.net/a")!, success: true, cached: true, bytes: 1, milliseconds: 1))
    #expect(await site.requests.first?.url?.host() == "api.mangadex.network")
}

@Test func requestsTakeTurns() async throws {
    let pacer = RequestPacer(gap: 0.1)
    let start = Date.now
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<5 { group.addTask { try await pacer.wait(opening: false) } }
        try await group.waitForAll()
    }
    #expect(Date.now.timeIntervalSince(start) >= 0.38)
}

@Test func aListThatStopsEarlyKeepsTheOldOne() async {
    let site = FakeSite { request in
        let first = request.url!.absoluteString.contains("offset=0")
        return (200, first ? feed([chapter(1, "1"), chapter(2, "2")], total: 3) : feed([], total: 3, offset: 2), [:])
    }
    await #expect(throws: SourceError.badResponse) { try await MangaDexSource(transport: site).chapters(seriesID: seriesID) }
}

@Test func hugePageNumbersAndUnsafeNamesAreRefused() async throws {
    let site = FakeSite(#"{"baseUrl":"https://example.network","chapter":{"hash":"h","data":["../../x"],"dataSaver":[]}}"#)
    let source = MangaDexSource(transport: site)
    #expect(try await source.popular(page: .max).items.isEmpty)
    #expect(try await source.popular(page: -5).items.isEmpty)
    await #expect(throws: SourceError.badResponse) { try await source.pages(chapterID: seriesID) }
}
