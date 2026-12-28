import EggikuSourceAPI
import Foundation

/// Direct public catalogs use their own IDs. Server-local IDs stay with the original account.
nonisolated extension HomeProvider {
    var sourceID: String {
        switch self {
        case .mangaDemon: "direct.mangademon"
        case .oneManga: "direct.onemangaco"
        case .atsumaru: "direct.atsumaru"
        case .asuraScans: "direct.asurascans"
        }
    }

    var host: String {
        switch self {
        case .mangaDemon: "demonicscans.org"
        case .oneManga: "1manga.co"
        case .atsumaru: "atsu.moe"
        case .asuraScans: "asurascans.com"
        }
    }

    var imageHosts: Set<String> {
        switch self {
        case .mangaDemon: [host, "readermc.org", "mangareadon.org"]
        case .oneManga: [host, "thumb.mghcdn.com", "imgx.mghcdn.com"]
        case .atsumaru, .asuraScans: [host, "cdn." + host]
        }
    }
}

nonisolated struct DirectSource: ComicSource {
    let provider: HomeProvider
    let transport: any HTTPTransport
    var id: String { provider.sourceID }
    var name: String { provider.rawValue }
    var origin: String { "https://" + provider.host }
    typealias Row = [String: Any]

    func search(_ query: SearchQuery, page: Int) async throws -> ResultPage<Series> {
        guard query.languages.contains("en"), query.ratings.contains(.suggestive) else {
            return ResultPage(items: [], hasMore: false)
        }
        return try await catalog(query.text, page: page, latest: false)
    }

    func popular(page: Int) async throws -> ResultPage<Series> {
        try await catalog("", page: page, latest: false)
    }

    func latest(page: Int) async throws -> ResultPage<Series> {
        try await catalog("", page: page, latest: true)
    }

    func reportImage(_ report: ImageReport) async {}

    func request(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        try Task.checkCancellation()
        let host = provider == .asuraScans ? "api.asurascans.com" : provider.host
        guard var parts = URLComponents(string: "https://" + host + path), parts.host == host else {
            throw SourceError.notFound
        }
        if !query.isEmpty {
            parts.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = parts.url else { throw SourceError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue(origin + "/", forHTTPHeaderField: "Referer")
        let (data, response) = try await transport.send(request)
        try Task.checkCancellation()
        guard response.url?.scheme == "https", response.url?.host == host else { throw SourceError.blocked }
        switch response.statusCode {
        case 200:
            guard data.count <= 12_000_000 else { throw SourceError.badResponse }
            return data
        case 401, 403, 451: throw SourceError.blocked
        case 404: throw SourceError.notFound
        case 429: throw SourceError.rateLimited(retryAt: nil)
        case 500...599: throw SourceError.serverUnavailable
        default: throw SourceError.badResponse
        }
    }

    func json(_ path: String, _ query: [String: String] = [:]) async throws -> Row {
        let data = try await request(path, query)
        guard let object = try? JSONSerialization.jsonObject(with: data), let row = object as? Row else { throw SourceError.badResponse }
        return row
    }

    func valid(_ value: String) -> Bool {
        guard let decoded = value.removingPercentEncoding else { return false }
        return !value.isEmpty && value.utf8.count <= 512 && decoded != "." && decoded != ".." &&
            decoded.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\?#:\r\n")) == nil
    }

    func image(_ value: String?) -> URL? {
        guard let value, !value.isEmpty else { return nil }
        let base = provider == .atsumaru ? "https://cdn.atsu.moe/static/" : origin + "/"
        guard let url = URL(string: value, relativeTo: URL(string: base))?.absoluteURL,
              url.scheme == "https", let host = url.host, provider.imageHosts.contains(host),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    func catalog(_ query: String, page: Int, latest: Bool) async throws -> ResultPage<Series> {
        guard (1...10000).contains(page) else { throw SourceError.notFound }
        let limit = 24
        var params = ["offset": String((page - 1) * limit), "limit": String(limit)]
        let rows: [Row]
        switch provider {
        case .atsumaru:
            if query.isEmpty {
                params["mediums"] = "Comic"
                if !latest { params["timeframe"] = "daily" }
                let result = try await json(latest ? "/api/home2/recentlyUpdated" : "/api/home2/popular", params)
                guard let items = result["items"] as? [Row] else { throw SourceError.badResponse }
                rows = items
            } else {
                let result = try await json("/collections/manga/documents/search", [
                    "q": query, "query_by": "title,englishTitle,otherNames", "page": String(page),
                    "per_page": String(limit), "filter_by": "isAdult:=false && medium:=Comic",
                    "include_fields": "id,title,posterMedium,isAdult,type",
                ])
                guard let hits = result["hits"] as? [Row] else { throw SourceError.badResponse }
                rows = hits.compactMap { $0["document"] as? Row }
            }
        case .asuraScans:
            if query.isEmpty { params["sort"] = latest ? "latest" : "popular" } else { params["search"] = query }
            let result = try await json("/api/series", params)
            guard let items = result["data"] as? [Row] else { throw SourceError.badResponse }
            rows = items
        case .oneManga, .mangaDemon:
            return try await htmlCatalog(query, page: page, latest: latest)
        }
        var seen = Set<String>()
        let items = rows.compactMap { entry($0) }.filter { seen.insert($0.id).inserted }
        return ResultPage(items: items, hasMore: rows.count == limit)
    }

    func entry(_ row: Row) -> Series? {
        let atsu = provider == .atsumaru
        guard row["isAdult"] as? Bool != true, let key = row[atsu ? "id" : "slug"] as? String,
              valid(key), let title = row["title"] as? String, !title.isEmpty else { return nil }
        let poster = (row["poster"] as? Row)?["largeImage"] as? String
        let thumbnail = (row["posterMedium"] as? String) ?? (row["cover"] as? String)
        let cover = poster ?? (row["largeImage"] as? String) ?? thumbnail
        let path = atsu ? "/manga/" + key : (row["public_url"] as? String ?? "/comics/" + key)
        let summary = (row[atsu ? "synopsis" : "description"] as? String)?
            .replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
        return Series(id: key, sourceID: id, title: title, summary: summary, rating: .suggestive,
                      layout: (row["type"] as? String)?.lowercased() == "manga" ? .rightToLeft : .strip,
                      coverURL: image(cover), webURL: path.hasPrefix("/") ? URL(string: origin + path) : nil)
    }

    func series(id key: String) async throws -> Series {
        guard valid(key) else { throw SourceError.notFound }
        let row: Row
        switch provider {
        case .atsumaru: row = try await json("/api/manga/page", ["id": key])
        case .asuraScans: row = try await json("/api/series/" + key)
        case .oneManga, .mangaDemon: return try await htmlSeries(key)
        }
        guard let details = row[provider == .atsumaru ? "mangaPage" : "series"] as? Row,
              let result = entry(details), result.id == key else { throw SourceError.notFound }
        return result
    }

    func chapters(seriesID key: String) async throws -> [Chapter] {
        guard valid(key) else { throw SourceError.notFound }
        let response: Row
        switch provider {
        case .atsumaru: response = try await json("/api/manga/allChapters", ["mangaId": key])
        case .asuraScans: response = try await json("/api/series/" + key + "/chapters")
        case .oneManga, .mangaDemon: return try await htmlChapters(key)
        }
        let atsu = provider == .atsumaru
        guard let rows = response[atsu ? "chapters" : "data"] as? [Row] else { throw SourceError.badResponse }
        var seen = Set<String>()
        return rows.compactMap { row -> Chapter? in
            guard row["is_premium"] as? Bool != true, row["locked"] as? Bool != true else { return nil }
            if let until = row["early_access_until"] as? String {
                let format = ISO8601DateFormatter()
                if until.contains(".") { format.formatOptions.insert(.withFractionalSeconds) }
                guard let date = format.date(from: until), date <= Date() else { return nil }
            }
            let number = (row["number"] as? NSNumber)?.stringValue
            let identifier = atsu ? (row["id"] as? String) : number
            guard let part = identifier, valid(part), seen.insert(part).inserted else { return nil }
            let date = (row["createdAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000) }
            return Chapter(id: key + "/" + part, seriesID: key, number: number, title: row["title"] as? String,
                           publishedAt: date, pageCount: row[atsu ? "pageCount" : "page_count"] as? Int ?? 0)
        }
    }

    func pages(chapterID: String) async throws -> PageSet {
        let parts = chapterID.components(separatedBy: "/")
        guard parts.count == 2, parts.allSatisfy({ valid($0) }) else { throw SourceError.notFound }
        let paths: [String]
        switch provider {
        case .atsumaru:
            let row = try await json("/api/read/chapter", ["mangaId": parts[0], "chapterId": parts[1]])
            guard let chapter = row["readChapter"] as? Row, chapter["id"] as? String == parts[1],
                  let pages = chapter["pages"] as? [Row] else { throw SourceError.noPages }
            paths = pages.compactMap { $0["image"] as? String }
            guard paths.count == pages.count else { throw SourceError.badResponse }
        case .asuraScans:
            let row = try await json("/api/series/\(parts[0])/chapters/\(parts[1])")
            guard let data = row["data"] as? Row, data["is_locked"] as? Bool == false,
                  let chapter = data["chapter"] as? Row, chapter["is_premium"] as? Bool != true,
                  let pages = chapter["pages"] as? [Row] else { throw SourceError.blocked }
            paths = pages.compactMap { $0["url"] as? String }
            guard paths.count == pages.count else { throw SourceError.badResponse }
        case .oneManga, .mangaDemon:
            paths = try await htmlPages(parts)
        }
        guard !paths.isEmpty else { throw SourceError.noPages }
        let pages = try paths.enumerated().map { index, path in
            guard let url = image(path) else { throw SourceError.badResponse }
            var request = URLRequest(url: url)
            request.setValue(origin + "/", forHTTPHeaderField: "Referer")
            return PageImage(index: index, request: request)
        }
        return PageSet(pages: pages, fetchedAt: Date())
    }
}
