import EggikuBackup
import EggikuSourceAPI
import Foundation

nonisolated extension DirectSource {
    private var demon: Bool { provider == .mangaDemon }

    private func html(_ path: String, _ query: [String: String] = [:]) async throws -> String {
        let data = try await request(path, query)
        guard let body = String(data: data, encoding: .utf8) else { throw SourceError.badResponse }
        if body.contains("cf-chl-") || body.contains("<title>Just a moment") { throw SourceError.blocked }
        return body
    }

    private func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let source = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: source.length)).compactMap {
            let range = $0.range(at: 1)
            return range.location == NSNotFound ? nil : source.substring(with: range)
        }
    }

    private func clean(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#x27;", with: "'").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func attribute(_ key: String, in tag: String) -> String? {
        matches("\\s" + key + #"\s*=\s*["']([^"']*)["']"#, in: tag).first.map(clean)
    }

    private func book(_ key: String, title: String, cover: String?, summary: String? = nil) -> Series {
        Series(id: key, sourceID: id, title: title, summary: summary, rating: .suggestive,
               layout: .strip, coverURL: image(cover), webURL: URL(string: origin + "/manga/" + key))
    }

    func htmlCatalog(_ query: String, page: Int, latest: Bool) async throws -> ResultPage<Series> {
        let body: String
        if demon {
            if !query.isEmpty {
                guard page == 1 else { return ResultPage(items: [], hasMore: false) }
                body = try await html("/search.php", ["manga": query])
            } else if latest {
                body = try await html("/lastupdates.php", ["list": String(page)])
            } else {
                body = try await html("/advanced.php", ["list": String(page), "status": "all", "orderby": "VIEWS DESC"])
            }
        } else {
            let route = query.isEmpty ? (latest ? "/updates" : "/popular") : "/search"
            body = try await html(route + (page == 1 ? "" : "/page/\(page)"), query.isEmpty ? [:] : ["q": query])
        }
        let cards = body.components(separatedBy: demon ? "<a " : "class=\"media-manga media\"").dropFirst()
        var seen = Set<String>()
        var items: [Series] = []
        for segment in cards {
            let card = String(segment.prefix(6000))
            if !demon && ["/genre/pornographic", "/genre/erotica", "/genre/smut", "/genre/hentai", "/genre/mature"].contains(where: { card.contains($0) }) { continue }
            guard let key = matches(#"href\s*=\s*["'](?:https://1manga\.co)?/manga/([^"'?#/]+)"#, in: card).first,
                  valid(key), !seen.contains(key),
                  let img = matches("(<img\\b[^>]+>)", in: card).first else { continue }
            let title: String?
            if demon {
                title = attribute("title", in: " " + String(card.prefix(while: { $0 != ">" }))) ??
                    matches(#"seach-right[^>]*>\s*<div[^>]*>([^<]+)"#, in: card).first.map(clean)
            } else {
                title = attribute("alt", in: img)
            }
            guard let title, !title.isEmpty else { continue }
            seen.insert(key)
            items.append(book(key, title: title, cover: attribute("src", in: img)))
        }
        if items.isEmpty && query.isEmpty && !body.contains("media-manga media") { throw SourceError.badResponse }
        let more = demon ? query.isEmpty && body.contains(">Next<") : body.contains("/page/\(page + 1)")
        return ResultPage(items: items, hasMore: more && !items.isEmpty)
    }

    private func detail(_ key: String, restoring: Bool = false) async throws -> String {
        let body = try await html("/manga/" + key)
        var genres = matches(#"/(?:genre|tag)/([^/?#"'<> ]+)"#, in: body).map { $0.removingPercentEncoding ?? $0 }
        if demon {
            // Manga Demon also lists genres as plain text, without genre links.
            for list in matches(#"(?s)<div\b[^>]*class\s*=\s*["'][^"']*\bgenres-list\b[^"']*["'][^>]*>(.*?)</div>"#, in: body) {
                for item in matches(#"(?s)<li\b[^>]*>(.*?)</li>"#, in: list) {
                    genres.append(clean(item.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)))
                }
            }
        }
        if AdultTags.found(in: genres) {
            if restoring { throw RestoreCheck.adult }
            throw SourceError.blocked
        }
        return body
    }

    func htmlSeries(_ key: String) async throws -> Series {
        let (series, _) = try await htmlDetails(key, restoring: false)
        return series
    }

    func htmlDetails(_ key: String, restoring: Bool) async throws -> (Series, Bool) {
        let body = try await detail(key, restoring: restoring)
        let tags = matches("(<meta\\b[^>]+>)", in: body)
        func meta(_ name: String) -> String? {
            guard let tag = tags.first(where: { attribute("property", in: $0)?.lowercased() == "og:" + name }) else { return nil }
            return attribute("content", in: tag)
        }
        var rated = false
        if restoring {
            for tag in tags {
                let field = (attribute("name", in: tag) ?? attribute("property", in: tag) ?? "").lowercased()
                let value = clean(attribute("content", in: tag) ?? "").lowercased()
                if ["keywords", "article:tag", "genre"].contains(field),
                   AdultTags.found(in: value.components(separatedBy: ",")) { throw RestoreCheck.adult }
                if ["rating", "contentrating", "content-rating"].contains(field) {
                    if ["general", "safe", "suggestive"].contains(value) { rated = true }
                    else if !["", "unknown", "unrated"].contains(value) { throw RestoreCheck.adult }
                }
            }
        }
        guard var title = meta("title"), !title.isEmpty else { throw SourceError.badResponse }
        if !demon {
            for suffix in [" - 1Manga.co", " - 1Manga"] where title.hasSuffix(suffix) {
                title.removeLast(suffix.count)
                break
            }
            guard !title.isEmpty else { throw SourceError.badResponse }
        }
        return (book(key, title: title, cover: meta("image"), summary: meta("description")), rated)
    }

    func htmlChapters(_ key: String) async throws -> [Chapter] {
        let body = try await detail(key)
        let links = matches(#"(<a\s+[^>]*href\s*=\s*["'][^"']+["'][^>]*>)"#, in: body)
        var seen = Set<String>()
        var chapters: [Chapter] = []
        for link in links {
            guard let href = attribute("href", in: link), let url = URL(string: href, relativeTo: URL(string: origin)),
                  url.host == provider.host, url.scheme == "https" else { continue }
            let number: String
            let part: String
            if demon {
                guard link.contains("chplinks"), url.path == "/chaptered.php",
                      let params = URLComponents(url: url, resolvingAgainstBaseURL: true)?.queryItems,
                      let manga = params.first(where: { $0.name == "manga" })?.value, Int(manga) != nil,
                      let value = params.first(where: { $0.name == "chapter" })?.value else { continue }
                number = value
                part = manga + "/" + value
            } else {
                guard url.path.hasPrefix("/chapter/\(key)/chapter-") else { continue }
                number = String(url.lastPathComponent.dropFirst("chapter-".count))
                part = key + "/" + number
            }
            guard valid(number), seen.insert(part).inserted else { continue }
            chapters.append(Chapter(id: part, seriesID: key, number: number, webURL: url.absoluteURL))
        }
        guard !chapters.isEmpty else { throw SourceError.badResponse }
        return chapters.sorted { $0.number?.compare($1.number ?? "", options: .numeric) == .orderedDescending }
    }

    func htmlPages(_ parts: [String]) async throws -> [String] {
        let body: String
        if demon {
            guard Int(parts[0]) != nil else { throw SourceError.notFound }
            body = try await html("/chaptered.php", ["manga": parts[0], "chapter": parts[1]])
        } else {
            body = try await html("/chapter/\(parts[0])/chapter-\(parts[1])")
        }
        return matches("(<img\\b[^>]+>)", in: body).compactMap { tag in
            guard let path = attribute("data-src", in: tag) ?? attribute("src", in: tag) else { return nil }
            if demon { return tag.contains("imgholder") ? path : nil }
            return image(path)?.host == "imgx.mghcdn.com" ? path : nil
        }
    }
}
