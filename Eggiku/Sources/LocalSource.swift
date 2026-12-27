import EggikuFiles
import EggikuSourceAPI
import Foundation

/// CBZ and ZIP comics you own, from Eggiku's folder in the Files app.
/// A folder is a series and the files in it are chapters. A loose file is a series of its own.
nonisolated struct LocalSource: ComicSource {
    static let sourceID = "files"
    static let scheme = "eggiku-file"
    let id = Self.sourceID
    let name = "My files"

    private static var root: URL { .documentsDirectory }

    /// Where a file is, refusing anything outside Eggiku's own folder.
    private static func locate(_ path: String) throws -> URL {
        guard !path.isEmpty, !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0 == "." || $0.isEmpty })
        else { throw SourceError.notFound }
        return root.appending(path: path)
    }

    private static func isComic(_ url: URL) -> Bool { ["cbz", "zip"].contains(url.pathExtension.lowercased()) }

    private static func contents(_ folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Chapter paths, oldest first.
    private static func files(_ seriesID: String) throws -> [String] {
        let place = try locate(seriesID)
        if isComic(place) { return [seriesID] }
        return contents(place).filter(isComic).map { "\(seriesID)/\($0.lastPathComponent)" }
    }

    private static func address(_ path: String, page: Int) -> URL? {
        var parts = URLComponents()
        parts.scheme = scheme
        parts.host = "page"
        parts.queryItems = [URLQueryItem(name: "file", value: path), URLQueryItem(name: "page", value: "\(page)")]
        return parts.url
    }

    static func data(for url: URL) throws -> Data {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let path = items.first(where: { $0.name == "file" })?.value, let page = items.first(where: { $0.name == "page" })?.value.flatMap(Int.init)
        else { throw SourceError.notFound }
        let archive = try ZipArchive(url: locate(path))
        let images = archive.images
        guard images.indices.contains(page) else { throw SourceError.notFound }
        return try archive.read(images[page])
    }

    private static func make(_ id: String) -> Series? {
        guard let first = try? files(id).first else { return nil }
        let title = (id as NSString).pathExtension.isEmpty ? id : (id as NSString).deletingPathExtension
        return Series(id: id, sourceID: sourceID, title: title, coverURL: address(first, page: 0))
    }

    private func all() -> [Series] { Self.contents(Self.root).compactMap { Self.make($0.lastPathComponent) } }

    @concurrent func search(_ query: SearchQuery, page: Int) async throws -> ResultPage<Series> {
        let found = page > 1 ? [] : all().filter { query.text.isEmpty || $0.title.localizedStandardContains(query.text) }
        return ResultPage(items: found, hasMore: false)
    }
    @concurrent func latest(page: Int) async throws -> ResultPage<Series> { ResultPage(items: page > 1 ? [] : all(), hasMore: false) }
    @concurrent func popular(page: Int) async throws -> ResultPage<Series> { ResultPage(items: page > 1 ? [] : all(), hasMore: false) }

    @concurrent func series(id: String) async throws -> Series {
        guard let series = Self.make(id) else { throw SourceError.notFound }
        return series
    }

    @concurrent func chapters(seriesID: String) async throws -> [Chapter] {
        let files = try Self.files(seriesID)
        return files.reversed().map { path in
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            return Chapter(id: path, seriesID: seriesID, number: nil, title: files.count == 1 ? "Read" : name)
        }
    }

    @concurrent func pages(chapterID: String) async throws -> PageSet {
        let images = try ZipArchive(url: Self.locate(chapterID)).images
        guard !images.isEmpty else { throw SourceError.noPages }
        return PageSet(pages: images.indices.compactMap { index in
            Self.address(chapterID, page: index).map { PageImage(index: index, request: URLRequest(url: $0)) }
        }, fetchedAt: .now)
    }

    func reportImage(_ report: ImageReport) async {}
}
