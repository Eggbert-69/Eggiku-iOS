import EggikuBackup
import EggikuSourceAPI
import Foundation
import Testing
@testable import Eggiku

private nonisolated struct RestoreFixture: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url else { throw SourceError.badResponse }
        if url.host == "1manga.co" { throw SourceError.blocked }
        let key = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "id" }?.value
        let json: String
        switch key {
        case "book": json = #"{"mangaPage":{"id":"book","title":"Sample","isAdult":false}}"#
        case "adult": json = #"{"mangaPage":{"id":"adult","title":"Sample","isAdult":true}}"#
        case "tag": json = #"{"mangaPage":{"id":"tag","title":"Sample","isAdult":false,"tags":[{"name":"Adult"}]}}"#
        case "unknown": json = #"{"mangaPage":{"id":"unknown","title":"Sample"}}"#
        default: throw SourceError.notFound
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(json.utf8), response)
    }
}

@MainActor struct RestoreSourceTests {
    @Test func sameSourceRestoreChecksRatingsKeepsProgressAndSurvivesABlockedSite() async throws {
        var backup = WireWriter()
        for catalog in [AndroidCatalog.oneManga, .atsumaru] {
            var source = WireWriter()
            source.text(1, catalog.name)
            source.number(2, catalog.rawValue)
            backup.data(101, source.bytes)
            for name in (catalog == .oneManga ? ["book"] : ["book", "adult", "tag", "unknown"]) {
                var title = WireWriter()
                title.number(1, catalog.rawValue)
                title.text(2, "/manga/" + name)
                title.text(3, "Sample")
                var chapter = WireWriter()
                chapter.text(1, "book/ch")
                chapter.number(6, 5)
                title.data(16, chapter.bytes)
                backup.data(1, title.bytes)
            }
        }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let file = folder.appending(path: "sample.tachibk")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(backup.bytes).write(to: file)
        let registry = SourceRegistry(all: [
            DirectSource(provider: .oneManga, transport: RestoreFixture()),
            DirectSource(provider: .atsumaru, transport: RestoreFixture()),
        ])
        let store = LibraryStore(folder: folder, sources: registry)
        let restore = BackupRestore()
        await restore.open(file)
        #expect(restore.picked.count == 5)
        await restore.restorePicked(into: store)
        #expect(restore.restoredCount == 1)
        #expect(restore.picked.count == 1)
        let entry = try #require(store.entries.first)
        #expect(entry.series.sourceID == HomeProvider.atsumaru.sourceID)
        #expect(store.records[entry.id]?.marks["book/ch"]?.page == 5)
        #expect(!SafeSeries.isSafe(entry.series))
        await restore.open(file)
        await restore.restorePicked(into: store)
        #expect(store.entries.count == 1)
    }
}

@MainActor struct LegacyChapterTests {
    @Test func oldSlugProgressRequiresOneExactChapter() throws {
        let catalog = AndroidCatalog.atsumaru
        var backup = WireWriter()
        var source = WireWriter()
        source.text(1, catalog.name)
        source.number(2, catalog.rawValue)
        backup.data(101, source.bytes)
        var title = WireWriter()
        title.number(1, catalog.rawValue)
        title.text(2, "/manga/bk/old-slug")
        title.text(3, "Example")
        var chapter = WireWriter()
        chapter.text(1, "old-slug/7")
        chapter.number(4, 1)
        title.data(16, chapter.bytes)
        backup.data(1, title.bytes)
        let choices = BackupChoices(try AndroidBackup(data: Data(backup.bytes)))
        let book = try #require(choices.titles.first)
        let first = Chapter(id: "bk/a", seriesID: "bk", number: "7")
        let other = Chapter(id: "bk/b", seriesID: "bk", number: "7")
        #expect(BackupRestore.marks(book, chapters: [first])[first.id]?.finished == true)
        #expect(BackupRestore.marks(book, chapters: [first, other]).isEmpty)
    }
}
