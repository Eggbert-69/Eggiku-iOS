import EggikuSourceAPI
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A source installed on your Suwayomi server.
public struct ServerSource: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var language: String
    public var isAdult: Bool
    public init(id: String, name: String, language: String, isAdult: Bool) {
        self.id = id
        self.name = name
        self.language = language
        self.isAdult = isAdult
    }
}

/// Asks your own Suwayomi server for things. The transport holds the address and sign-in, so neither is seen here.
public struct SuwayomiServer: Sendable {
    /// Picture addresses use this instead of the server's, so nothing saved or shared ever contains it.
    /// The host is the account's private code, which keeps accounts apart.
    public static let scheme = "eggiku-home"

    public let profile: String
    private let transport: any HTTPTransport

    public init(profile: String, transport: any HTTPTransport) {
        self.profile = profile
        self.transport = transport
    }

    /// The server path of a picture address, if it's one this app may load.
    public static func path(of url: URL) -> String? {
        guard url.scheme == scheme, isPicture(url.path), url.query == nil else { return nil }
        return url.path
    }

    static func isPicture(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst().map(String.init)
        guard parts.count >= 5, Array(parts[0...2]) == ["api", "v1", "manga"], Int(parts[3]) != nil else { return false }
        if parts.count == 5 { return parts[4] == "thumbnail" }
        return parts.count == 8 && parts[4] == "chapter" && Int(parts[5]) != nil && parts[6] == "page" && Int(parts[7]) != nil
    }

    func picture(_ path: String?) -> URL? {
        // Newer servers add a cache marker after a question mark. It isn't needed.
        guard let path = path?.split(separator: "?").first.map(String.init), Self.isPicture(path) else { return nil }
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = profile
        parts.path = path
        return parts.url
    }

    public func sources() async throws -> [ServerSource] {
        struct Reply: Decodable {
            struct Nodes: Decodable { var nodes: [Node] }
            struct Node: Decodable { var id: String, name: String, lang: String, isNsfw: Bool }
            var sources: Nodes
        }
        let reply: Reply = try await ask("query { sources { nodes { id name lang isNsfw } } }")
        return reply.sources.nodes.map { ServerSource(id: $0.id, name: $0.name, language: $0.lang, isAdult: $0.isNsfw) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private struct Question: Encodable { var query: String, variables: [String: Value] }
    private struct Problem: Decodable { var message: String? }
    private struct Problems: Decodable { var errors: [Problem]? }
    private struct Answer<Reply: Decodable>: Decodable { var data: Reply }

    func ask<Reply: Decodable>(_ query: String, _ values: [String: Value] = [:]) async throws -> Reply {
        // Only the path matters. The transport fills in where the server really is.
        var request = URLRequest(url: URL(string: "\(Self.scheme)://\(profile)/api/graphql")!, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(Question(query: query, variables: values))
        let (data, response) = try await transport.send(request)
        try Self.accept(response)
        // Read first, because a failed request also leaves the rest of the reply empty.
        guard let problems = try? JSONDecoder().decode(Problems.self, from: data) else {
            throw response.mimeType == "text/html" ? SourceError.blocked : SourceError.badResponse
        }
        if let problem = problems.errors?.first {
            let text = (problem.message ?? "").prefix(300).lowercased()
            // The site behind the source is checking or refusing the server. That's never worked around.
            if ["cloudflare", "captcha", "http error 403", "http error 401"].contains(where: text.contains) { throw SourceError.blocked }
            if text.contains("http error 429") { throw SourceError.rateLimited(retryAt: nil) }
            if text.contains("not found") || text.contains("collection is empty") || text.contains("nosuchelement") || text.contains("http error 404") { throw SourceError.notFound }
            throw SourceError.serverUnavailable
        }
        guard let answer = try? JSONDecoder().decode(Answer<Reply>.self, from: data) else { throw SourceError.badResponse }
        return answer.data
    }

    /// Suwayomi refuses signed-out requests with a 404 that also asks for a sign-in, so that is checked first.
    public static func wantsSignIn(_ response: HTTPURLResponse) -> Bool {
        response.statusCode == 401 || response.value(forHTTPHeaderField: "WWW-Authenticate") != nil
    }

    static func accept(_ response: HTTPURLResponse) throws {
        if wantsSignIn(response) { throw SourceError.blocked }
        switch response.statusCode {
        case 200: return
        case 300..<400, 403: throw SourceError.blocked
        case 404: throw SourceError.notFound
        case 429: throw SourceError.rateLimited(retryAt: nil)
        case 500...: throw SourceError.serverUnavailable
        default: throw SourceError.badResponse
        }
    }

    enum Value: Encodable, Sendable {
        case number(Int), text(String), group([String: Value])
        func encode(to encoder: any Encoder) throws {
            var box = encoder.singleValueContainer()
            switch self {
            case .number(let value): try box.encode(value)
            case .text(let value): try box.encode(value)
            case .group(let value): try box.encode(value)
            }
        }
    }
}

/// Any source on the server, whatever it is.
public struct SuwayomiSource: ComicSource {
    public static let prefix = "suwayomi."
    public let id: String
    public let name: String
    private let source: ServerSource
    private let server: SuwayomiServer

    public init(_ source: ServerSource, server: SuwayomiServer) {
        self.source = source
        self.server = server
        name = source.name
        // The account's code keeps two servers' libraries apart. Numbers from one mean nothing on the other.
        id = "\(Self.prefix)\(server.profile).\(source.id)"
    }

    private struct Manga: Decodable {
        var id: Int
        var sourceId: String
        var title: String
        var genre: [String]?
        var author, artist, description, thumbnailUrl, status, realUrl: String?
    }
    private static let fields = "id sourceId title genre author artist description thumbnailUrl status realUrl"

    private func series(_ manga: Manga) -> Series {
        let tags = manga.genre ?? []
        let lower = Set(tags.map { $0.lowercased() })
        let adult = source.isAdult || !lower.isDisjoint(with: ["hentai", "smut", "adult", "erotica", "pornographic", "mature"])
        let status: SeriesStatus = switch manga.status {
        case "ONGOING": .ongoing
        case "COMPLETED", "PUBLISHING_FINISHED": .completed
        case "CANCELLED": .cancelled
        case "ON_HIATUS": .hiatus
        default: .unknown
        }
        let cover = server.picture(manga.thumbnailUrl)
        let strips: Set = ["long strip", "webtoon", "manhwa", "manhua", "full color"]
        return Series(
            id: String(manga.id), sourceID: id, title: manga.title, summary: manga.description,
            authors: [manga.author].compactMap { $0 }, artists: [manga.artist].compactMap { $0 }, tags: tags, status: status,
            // Servers don't say how a title is rated, so it's never called safe.
            rating: adult ? .pornographic : .suggestive,
            layout: lower.isDisjoint(with: strips) ? .unknown : .strip, coverURL: cover, fullCoverURL: cover,
            webURL: manga.realUrl.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil })
    }

    private func browse(_ type: String, _ query: SearchQuery, _ page: Int) async throws -> ResultPage<Series> {
        struct Reply: Decodable {
            struct Shelf: Decodable { var hasNextPage: Bool, mangas: [Manga] }
            var fetchSourceManga: Shelf
        }
        guard page >= 1, page <= 10_000, query.ratings.contains(source.isAdult ? .pornographic : .suggestive) else { return ResultPage(items: [], hasMore: false) }
        var input: [String: SuwayomiServer.Value] = ["source": .text(source.id), "page": .number(page), "type": .text(type)]
        if type == "SEARCH" { input["query"] = .text(query.text) }
        let reply: Reply = try await server.ask("""
            mutation($input: FetchSourceMangaInput!) { fetchSourceManga(input: $input) { hasNextPage mangas { \(Self.fields) } } }
            """, ["input": .group(input)])
        let items = reply.fetchSourceManga.mangas.filter { $0.sourceId == source.id }.map(series).filter { query.ratings.contains($0.rating) }
        return ResultPage(items: items, hasMore: reply.fetchSourceManga.hasNextPage)
    }

    public func search(_ query: SearchQuery, page: Int) async throws -> ResultPage<Series> {
        try await browse(query.text.isEmpty ? "POPULAR" : "SEARCH", query, page)
    }
    public func latest(page: Int) async throws -> ResultPage<Series> { try await browse("LATEST", SearchQuery(), page) }
    public func popular(page: Int) async throws -> ResultPage<Series> { try await browse("POPULAR", SearchQuery(), page) }

    private func number(_ id: String) throws -> SuwayomiServer.Value {
        guard let value = Int32(id), value > 0 else { throw SourceError.notFound }
        return .number(Int(value))
    }

    public func series(id: String) async throws -> Series {
        struct Reply: Decodable {
            struct Box: Decodable { var manga: Manga }
            var fetchManga: Box
        }
        let reply: Reply = try await server.ask("mutation($id: Int!) { fetchManga(input: {id: $id}) { manga { \(Self.fields) } } }", ["id": number(id)])
        guard reply.fetchManga.manga.sourceId == source.id else { throw SourceError.notFound }
        return series(reply.fetchManga.manga)
    }

    public func chapters(seriesID: String) async throws -> [Chapter] {
        struct Item: Decodable {
            var id: Int, name: String, chapterNumber: Double, sourceOrder: Int
            var pageCount: Int?
            var uploadDate, realUrl, scanlator: String?
        }
        struct Reply: Decodable {
            struct Box: Decodable { var chapters: [Item] }
            var fetchChapters: Box
        }
        let reply: Reply = try await server.ask("""
            mutation($id: Int!) { fetchChapters(input: {mangaId: $id}) { chapters { id name chapterNumber sourceOrder pageCount uploadDate realUrl scanlator } } }
            """, ["id": number(seriesID)])
        return reply.fetchChapters.chapters.sorted { $0.sourceOrder > $1.sourceOrder }.map { item in
            Chapter(
                id: String(item.id), seriesID: seriesID, number: Self.label(item.chapterNumber), title: item.name, language: source.language,
                groups: [item.scanlator].compactMap { $0 },
                publishedAt: item.uploadDate.flatMap(Double.init).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0 / 1000) : nil },
                // The server says -1 until it has opened the chapter.
                pageCount: max(0, item.pageCount ?? 0), webURL: item.realUrl.flatMap(URL.init(string:)))
        }
    }

    static func label(_ number: Double) -> String? {
        guard number >= 0, number < 1_000_000 else { return nil }
        // Servers store 10.1 as 10.100000381, so round before showing it.
        let hundredths = Int((number * 100).rounded())
        let whole = hundredths / 100, rest = hundredths % 100
        return rest == 0 ? "\(whole)" : rest % 10 == 0 ? "\(whole).\(rest / 10)" : "\(whole).\(rest < 10 ? "0" : "")\(rest)"
    }

    public func pages(chapterID: String) async throws -> PageSet {
        struct Reply: Decodable {
            struct Owner: Decodable { var sourceId: String }
            struct Item: Decodable { var manga: Owner }
            struct Box: Decodable { var pages: [String], chapter: Item }
            var fetchChapterPages: Box
        }
        let reply: Reply = try await server.ask("""
            mutation($id: Int!) { fetchChapterPages(input: {chapterId: $id}) { pages chapter { manga { sourceId } } } }
            """, ["id": number(chapterID)])
        guard reply.fetchChapterPages.chapter.manga.sourceId == source.id else { throw SourceError.notFound }
        guard !reply.fetchChapterPages.pages.isEmpty else { throw SourceError.noPages }
        let pages = try reply.fetchChapterPages.pages.enumerated().map { index, path in
            guard let url = server.picture(path) else { throw SourceError.badResponse }
            return PageImage(index: index, request: URLRequest(url: url))
        }
        return PageSet(pages: pages, fetchedAt: .now)
    }

    /// Pages come from your own server, so there's nobody to report to.
    public func reportImage(_ report: ImageReport) async {}
}
