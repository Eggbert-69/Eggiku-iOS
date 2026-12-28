import EggikuBackup
import EggikuSourceAPI
import Foundation
import Testing
@testable import Eggiku

private nonisolated struct ExtensionRestoreTransport: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { throw SourceError.badResponse }
        switch url.host {
        case HomeProvider.atsumaru.host:
            return (Data(#"{"mangaPage":{"id":"book","title":"Sample","isAdult":false}}"#.utf8), response)
        case HomeProvider.mangaDemon.host:
            return (Data(#"<meta property="og:title" content="Sample">"#.utf8), response)
        case HomeProvider.oneManga.host:
            throw SourceError.blocked
        default:
            throw SourceError.notFound
        }
    }
}

@MainActor struct ExtensionRestoreTests {
    @Test func repeatedRestoreKeepsReadingDataSeparateForIdenticalSlugs() async throws {
        let cases: [(Int64, AndroidCatalog, String, String, String, Int64)] = [
            (2_900_023_289_777_642_714, .mangaDemon, "/manga/book", "/chaptered.php?manga=9&chapter=2", "9/2", 3),
            (2_327_480_808_438_768_017, .atsumaru, "book", "book/ch", "book/ch", 4),
            (AndroidCatalog.oneManga.rawValue, .oneManga, "/manga/book", "/book/chapter-2", "book/2", 5),
        ]
        var backup = WireWriter()
        for (sourceID, catalog, path, url, _, stars) in cases {
            var source = WireWriter(), title = WireWriter(), chapter = WireWriter(), visit = WireWriter(), category = WireWriter()
            source.number(2, sourceID)
            source.text(1, catalog.name)
            backup.data(101, source.bytes)
            category.number(2, stars)
            category.text(1, "Shelf \(stars)")
            backup.data(2, category.bytes)
            title.number(1, sourceID)
            title.text(2, path)
            title.text(3, "Sample")
            title.number(17, stars)
            title.number(1102, stars)
            chapter.text(1, url)
            chapter.number(6, 7)
            title.data(16, chapter.bytes)
            visit.text(1, url)
            visit.number(2, 1_760_000_000_000)
            visit.number(3, stars * 60_000)
            title.data(104, visit.bytes)
            backup.data(1, title.bytes)
        }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "sample.tachibk")
        try Data(backup.bytes).write(to: file)
        let registry = SourceRegistry(all: [
            DirectSource(provider: .atsumaru, transport: ExtensionRestoreTransport()),
            DirectSource(provider: .mangaDemon, transport: ExtensionRestoreTransport()),
            DirectSource(provider: .oneManga, transport: ExtensionRestoreTransport()),
        ])
        for _ in 0..<2 {
            let library = LibraryStore(folder: folder, sources: registry)
            let restore = BackupRestore()
            await restore.open(file)
            #expect(restore.choices?.missingSources.isEmpty == true)
            await restore.restorePicked(into: library)
            #expect(restore.unrated.count == 1)
            #expect(restore.backupOnlyIDs.count == 1)
            restore.confirmAllUnrated()
            await restore.restorePicked(into: library)
            await restore.importBackupOnly(restore.backupOnlyIDs, into: library)
            #expect(restore.restoredCount == 3)
            #expect(library.entries.count == 3 && library.history.count == 3)
            #expect(library.categories.filter { $0.hasPrefix("Shelf ") } == ["Shelf 3", "Shelf 4", "Shelf 5"])
            for (_, catalog, _, _, chapterID, stars) in cases {
                let key = SeriesKey(sourceID: catalog.sourceID, seriesID: "book")
                let visit = try #require(library.history.first { $0.id == key })
                #expect(visit.chapter.id == chapterID && visit.page == 7)
                #expect(visit.readAt == Date(timeIntervalSince1970: 1_760_000_000))
                #expect(library.entry(key)?.categories == ["Shelf \(stars)"])
                #expect(library.rating(key) == Int(stars))
                #expect(library.logs[key]?.map(\.seconds) == [Double(stars * 60)])
                #expect(library.logs[key]?.first?.chapter == chapterID)
            }
            await restore.bringReadingOnly(into: library)
            #expect(restore.broughtCount == 0)
        }
    }
}
