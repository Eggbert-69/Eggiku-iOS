import EggikuSourceAPI
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public actor MangaDexSource: ComicSource {
    public nonisolated let id = "mangadex"
    public nonisolated let name = "MangaDex"

    private static let agent = "Eggiku/1.0"
    private let transport: any HTTPTransport
    private let pacer: RequestPacer

    public init(transport: any HTTPTransport) {
        self.transport = transport
        pacer = RequestPacer()
    }

    // MARK: Browsing

    public func search(_ query: SearchQuery, page: Int) async throws -> ResultPage<Series> {
        let text = query.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return try await list(query, page: page, extra: text.isEmpty ? [("order[followedCount]", "desc")] : [("title", text), ("order[relevance]", "desc")])
    }

    public func latest(page: Int) async throws -> ResultPage<Series> {
        try await list(SearchQuery(), page: page, extra: [("order[latestUploadedChapter]", "desc")])
    }

    public func popular(page: Int) async throws -> ResultPage<Series> {
        try await list(SearchQuery(), page: page, extra: [("order[followedCount]", "desc")])
    }

    private func list(_ query: SearchQuery, page: Int, extra: [(String, String)]) async throws -> ResultPage<Series> {
        let limit = 30
        // MangaDex refuses anything past the first 10,000 results.
        guard page >= 1, page <= 10_000 / limit, !query.ratings.isEmpty else { return ResultPage(items: [], hasMore: false) }
        let offset = (page - 1) * limit
        var items = [("limit", "\(limit)"), ("offset", "\(offset)"), ("hasAvailableChapters", "true")] + Self.seriesIncludes + extra
        items += query.languages.map { ("availableTranslatedLanguage[]", $0) }
        items += query.ratings.map { ("contentRating[]", $0.rawValue) }
        let reply: ListReply<MangaData> = try await get("/manga", items)
        return ResultPage(items: reply.data.map(series).filter { query.ratings.contains($0.rating) }, hasMore: reply.offset + reply.data.count < reply.total && !reply.data.isEmpty)
    }

    public func series(id: String) async throws -> Series {
        let reply: OneReply<MangaData> = try await get("/manga/\(try checked(id))", Self.seriesIncludes)
        return series(reply.data)
    }

    public func series(ids: [String]) async throws -> [Series] {
        let ids = try ids.map(checked)
        var all: [Series] = []
        // MangaDex answers for up to 100 at a time.
        for start in stride(from: 0, to: ids.count, by: 100) {
            let part = Set(ids[start..<min(start + 100, ids.count)])
            // Every rating is asked for, so one left out really is missing and not just filtered.
            let items = [("limit", "100")] + Self.seriesIncludes + part.sorted().map { ("ids[]", $0) } + ContentRating.allCases.map { ("contentRating[]", $0.rawValue) }
            let reply: ListReply<MangaData> = try await get("/manga", items)
            all += reply.data.map { series($0) }.filter { part.contains($0.id) }
        }
        return all
    }

    // MARK: Reading

    public func chapters(seriesID: String) async throws -> [Chapter] {
        let seriesID = try checked(seriesID)
        let path = "/manga/\(seriesID)/feed"
        let limit = 500
        var all: [Chapter] = []
        var seen = Set<String>()
        var offset = 0
        while offset + limit <= 10_000 {
            var items = [("limit", "\(limit)"), ("offset", "\(offset)"), ("translatedLanguage[]", "en"), ("includes[]", "scanlation_group"),
                         ("includeFutureUpdates", "0"), ("order[chapter]", "desc"), ("order[readableAt]", "desc")]
            items += ContentRating.allCases.map { ("contentRating[]", $0.rawValue) }
            let reply: ListReply<ChapterData> = try await get(path, items)
            all += reply.data.compactMap { chapter($0, seriesID) }.filter { seen.insert($0.id).inserted }
            // Replies can be shorter than asked for, so move on by what actually came.
            offset += reply.data.count
            if offset >= reply.total { break }
            // A list that stops early would make chapters vanish, so the old list is kept instead.
            if reply.data.isEmpty { throw SourceError.badResponse }
        }
        return Self.newestFirst(all)
    }

    public func pages(chapterID: String) async throws -> PageSet {
        let reply: AtHomeReply = try await get("/at-home/server/\(try checked(chapterID))", [], opening: true)
        guard !reply.chapter.data.isEmpty else { throw SourceError.noPages }
        guard let base = URL(string: reply.baseUrl), base.scheme == "https" else { throw SourceError.badResponse }
        let small = reply.chapter.dataSaver?.count == reply.chapter.data.count ? reply.chapter.dataSaver ?? [] : []
        // These go into addresses, so anything that could point elsewhere is refused.
        guard !([reply.chapter.hash] + reply.chapter.data + small).contains(where: { $0.isEmpty || $0.contains("/") || $0.hasPrefix(".") }) else { throw SourceError.badResponse }
        let pages = reply.chapter.data.enumerated().map { index, file in
            PageImage(
                index: index,
                request: Self.request(base.appending(path: "data/\(reply.chapter.hash)/\(file)")),
                smallRequest: small.indices.contains(index) ? Self.request(base.appending(path: "data-saver/\(reply.chapter.hash)/\(small[index])")) : nil)
        }
        return PageSet(pages: pages, fetchedAt: .now)
    }

    /// Tells the volunteer image network how a page loaded. MangaDex's own servers don't want reports.
    public func reportImage(_ report: ImageReport) async {
        guard let host = report.url.host(), host != "mangadex.org", !host.hasSuffix(".mangadex.org") else { return }
        struct Body: Encodable {
            var url: String, success: Bool, cached: Bool, bytes: Int, duration: Int
        }
        var request = Self.request(URL(string: "https://api.mangadex.network/report")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(Body(
            url: report.url.absoluteString, success: report.success, cached: report.cached, bytes: report.bytes, duration: report.milliseconds))
        _ = try? await transport.send(request)
    }

    // MARK: Requests

    private static let seriesIncludes = [("includes[]", "cover_art"), ("includes[]", "author"), ("includes[]", "artist")]

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        return request
    }

    /// IDs go into addresses, so only real ones are accepted.
    private func checked(_ id: String) throws -> String {
        guard let uuid = UUID(uuidString: id) else { throw SourceError.notFound }
        return uuid.uuidString.lowercased()
    }

    private func get<Reply: Decodable>(_ path: String, _ items: [(String, String)], opening: Bool = false, retried: Bool = false) async throws -> Reply {
        try await pacer.wait(opening: opening)
        var address = URLComponents(string: "https://api.mangadex.org")!
        address.path = path
        if !items.isEmpty { address.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) } }
        // A plus sign in a search would otherwise be read as a space.
        address.percentEncodedQuery = address.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = address.url else { throw SourceError.badResponse }
        let (data, response) = try await transport.send(Self.request(url))
        switch response.statusCode {
        case 200: break
        case 404: throw SourceError.notFound
        case 429:
            let header = response.value(forHTTPHeaderField: "X-RateLimit-Retry-After") ?? response.value(forHTTPHeaderField: "Retry-After")
            let number = header.flatMap(Double.init)
            let date = number.map { $0 > 1_000_000_000 ? Date(timeIntervalSince1970: $0) : Date.now.addingTimeInterval($0) }
            await pacer.block(until: date ?? .now.addingTimeInterval(60))
            if !retried, let date, date.timeIntervalSinceNow <= RequestPacer.shortWait {
                return try await get(path, items, opening: opening, retried: true)
            }
            throw SourceError.rateLimited(retryAt: date)
        case 401, 403: throw SourceError.blocked
        case 500...: throw SourceError.serverUnavailable
        default: throw SourceError.badResponse
        }
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(Reply.self, from: data)
        } catch {
            // A web page instead of data means the site is checking or refusing us. That's never worked around.
            throw response.mimeType == "text/html" ? SourceError.blocked : SourceError.badResponse
        }
    }

    // MARK: Converting

    private func series(_ data: MangaData) -> Series {
        let info = data.attributes
        let links = data.relationships ?? []
        let others = info.altTitles ?? []
        let title = info.title.english ?? others.lazy.compactMap(\.english).first ?? info.title.any ?? "Untitled"
        var seen: Set = [title]
        let names = ([info.title.any] + others.map(\.any)).compactMap { $0 }.filter { seen.insert($0).inserted }
        let tags = (info.tags ?? []).compactMap(\.attributes.name.any)
        let file = links.first { $0.type == "cover_art" }?.attributes?.fileName
        let cover = file.flatMap { URL(string: "https://uploads.mangadex.org/covers/\(data.id)/\($0)") }
        func people(_ type: String) -> [String] { links.filter { $0.type == type }.compactMap(\.attributes?.name) }
        let layout: ReadingLayout = tags.contains("Long Strip") || ["ko", "zh", "zh-hk"].contains(info.originalLanguage) ? .strip
            : info.originalLanguage == "ja" ? .rightToLeft : .leftToRight
        return Series(
            id: data.id, sourceID: id, title: title, alternateTitles: names, summary: info.description?.any,
            authors: people("author"), artists: people("artist"), tags: tags,
            status: info.status.flatMap(SeriesStatus.init) ?? .unknown,
            // Anything missing or unrecognised is treated as adult, so it can't slip into a normal search.
            rating: info.contentRating.flatMap(ContentRating.init) ?? .pornographic,
            layout: layout, coverURL: cover.map { URL(string: $0.absoluteString + ".512.jpg")! }, fullCoverURL: cover,
            webURL: URL(string: "https://mangadex.org/title/\(data.id)"))
    }

    private func chapter(_ data: ChapterData, _ seriesID: String) -> Chapter? {
        let info = data.attributes
        let external = info.externalUrl.flatMap(URL.init(string:))
        let count = info.pages ?? 0
        guard info.isUnavailable != true, count > 0 || external != nil else { return nil }
        func text(_ value: String?) -> String? { value.flatMap { $0.isEmpty ? nil : $0 } }
        return Chapter(
            id: data.id, seriesID: seriesID, number: text(info.chapter), volume: text(info.volume), title: text(info.title),
            language: info.translatedLanguage ?? "en",
            groups: (data.relationships ?? []).filter { $0.type == "scanlation_group" }.compactMap(\.attributes?.name),
            publishedAt: info.readableAt, pageCount: count, externalURL: external,
            webURL: URL(string: "https://mangadex.org/chapter/\(data.id)"))
    }

    static func newestFirst(_ chapters: [Chapter]) -> [Chapter] {
        func value(_ text: String?) -> Double { text.flatMap(Double.init) ?? -1 }
        // The newest chapters often have no volume yet, so those count as latest.
        func volume(_ text: String?) -> Double { text.flatMap(Double.init) ?? .infinity }
        let restarts = chapters.restartsEachVolume
        return chapters.sorted { a, b in
            if restarts, volume(a.volume) != volume(b.volume) { return volume(a.volume) > volume(b.volume) }
            if value(a.number) != value(b.number) { return value(a.number) > value(b.number) }
            return (a.publishedAt ?? .distantPast) > (b.publishedAt ?? .distantPast)
        }
    }
}
