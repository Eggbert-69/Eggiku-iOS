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
        case "second": json = #"{"mangaPage":{"id":"second","title":"Sample","tags":["Suggestive"]}}"#
        case "unknown": json = #"{"mangaPage":{"id":"unknown","title":"Sample"}}"#
        default: throw SourceError.notFound
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(json.utf8), response)
    }
}

@MainActor struct RestoreSourceTests {
    @Test func backupOnlyNeedsSeparateApprovalAndPreservesMarks() async throws {
        let catalog = AndroidCatalog.oneManga
        var backup = WireWriter()
        var source = WireWriter()
        source.text(1, catalog.name)
        source.number(2, catalog.rawValue)
        backup.data(101, source.bytes)
        for name in ["first", "second", "restricted"] {
            var title = WireWriter()
            title.number(1, catalog.rawValue)
            title.text(2, "/manga/" + name)
            title.text(3, name)
            if name == "restricted" { title.text(7, "Adult") }
            var chapter = WireWriter()
            chapter.text(1, "/" + name + "/chapter-3")
            chapter.number(6, 7)
            title.data(16, chapter.bytes)
            backup.data(1, title.bytes)
        }
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "test.tachibk")
        try Data(backup.bytes).write(to: file)
        let registry = SourceRegistry(all: [DirectSource(provider: .oneManga, transport: RestoreFixture())])
        let store = LibraryStore(folder: folder, sources: registry)
        let restore = BackupRestore()
        await restore.open(file)
        #expect(restore.choices?.adult == 1)
        #expect(restore.backupOnlyIDs.isEmpty)
        await restore.restorePicked(into: store)
        let both = restore.backupOnlyIDs
        #expect(both.count == 2 && restore.unrated.isEmpty)
        restore.confirmAllUnrated()
        #expect(store.entries.isEmpty)
        restore.pick(["\(catalog.rawValue)|second"], false)
        await restore.importBackupOnly(both, into: store)
        #expect(store.entries.isEmpty)
        await restore.importBackupOnly(restore.backupOnlyIDs, into: store)
        let entry = try #require(store.entries.first)
        #expect(store.entries.count == 1 && entry.series.id == "first")
        #expect(entry.series.sourceID == HomeProvider.oneManga.sourceID)
        #expect(store.records[entry.id]?.marks["first/3"]?.page == 7)
        #expect(restore.restoredCount == 1 && restore.backupOnlyIDs.isEmpty)
        await restore.open(file)
        #expect(restore.backupOnlyIDs.isEmpty)
    }

    @Test func sameSourceRestoreChecksRatingsKeepsProgressAndSurvivesABlockedSite() async throws {
        var backup = WireWriter()
        for catalog in [AndroidCatalog.oneManga, .atsumaru] {
            var source = WireWriter()
            source.text(1, catalog.name)
            source.number(2, catalog.rawValue)
            backup.data(101, source.bytes)
            for name in (catalog == .oneManga ? ["book"] : ["book", "adult", "tag", "unknown", "second"]) {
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
        #expect(restore.picked.count == 6)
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
        let unknown = "\(AndroidCatalog.atsumaru.rawValue)|unknown"
        let adult = "\(AndroidCatalog.atsumaru.rawValue)|adult"
        let tagged = "\(AndroidCatalog.atsumaru.rawValue)|tag"
        let second = "\(AndroidCatalog.atsumaru.rawValue)|second"
        #expect(restore.unrated == [unknown, second])
        #expect(restore.results[unknown] == .needsReview)
        #expect(restore.excluded == [adult, tagged])
        restore.pick([unknown, adult, tagged], true)
        #expect(restore.picked.isDisjoint(with: [unknown, adult, tagged]))
        restore.confirmUnrated(adult)
        restore.confirmUnrated(tagged)
        #expect(restore.picked.isDisjoint(with: [adult, tagged]))
        restore.confirmUnrated(unknown)
        #expect(restore.picked.contains(unknown))
        #expect(restore.pendingUnrated == [second])
        restore.pick([unknown], false)
        restore.pick([unknown], true)
        #expect(!restore.picked.contains(unknown))
        restore.confirmUnrated(unknown)
        await restore.open(file)
        #expect(restore.unrated.isEmpty)
        await restore.restorePicked(into: store)
        #expect(store.entries.count == 1)
        #expect(restore.pendingUnrated == [unknown, second])
        restore.pick(Array(restore.picked), false)
        restore.confirmAllUnrated()
        #expect(restore.picked == [unknown, second])
        #expect(restore.pendingUnrated.isEmpty)
        await restore.restorePicked(into: store)
        #expect(restore.results[unknown] == .restored)
        #expect(restore.results[second] == .restored)
        #expect(store.entries.count == 3)
        restore.confirmAllUnrated()
        #expect(restore.picked.isEmpty)
        #expect(restore.unrated.isEmpty)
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

private nonisolated struct HTMLRestoreFixture: HTTPTransport {
    let extra: String
    var name = "Sample"

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.path == "/manga/book",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { throw SourceError.notFound }
        return (Data((#"<meta property="og:title" content="\#(name)">"# + extra).utf8), response)
    }
}

@MainActor struct UnratedRestoreTests {
    private func choice(_ name: String) throws -> BackupChoices.Title {
        var backup = WireWriter()
        var source = WireWriter()
        source.text(1, AndroidCatalog.oneManga.name)
        source.number(2, AndroidCatalog.oneManga.rawValue)
        backup.data(101, source.bytes)
        var title = WireWriter()
        title.number(1, AndroidCatalog.oneManga.rawValue)
        title.text(2, "/manga/book")
        title.text(3, name)
        backup.data(1, title.bytes)
        let choices = BackupChoices(try AndroidBackup(data: Data(backup.bytes)))
        return try #require(choices.titles.first)
    }

    @Test func brandedTitleMatchesOnlyTheOriginalSeries() async throws {
        let source = DirectSource(provider: .oneManga, transport: HTMLRestoreFixture(extra: "", name: "Sample - 1Manga.co"))
        let title = try choice("Sample")
        await #expect(throws: RestoreCheck.unrated) { try await source.restoreSeries(title) }
        let approved = try await source.restoreSeries(title, allowUnrated: true)
        #expect(approved?.title == "Sample")
    }

    @Test func plainMangaDemonGenresAreChecked() async throws {
        let extra = #"<div class="genres-list"><li>Action</li><li>Adult</li></div>"#
        let source = DirectSource(provider: .mangaDemon, transport: HTMLRestoreFixture(extra: extra))
        await #expect(throws: RestoreCheck.adult) { try await source.htmlDetails("book", restoring: true) }
    }

    @Test func approvalCannotOverrideChangedTitleOrAdultTags() async throws {
        let source = DirectSource(provider: .oneManga, transport: HTMLRestoreFixture(extra: ""))
        let title = try choice("Sample")
        await #expect(throws: RestoreCheck.unrated) { try await source.restoreSeries(title) }
        let selected = try await source.restoreSeries(title, allowUnrated: true)
        #expect(selected?.id == "book")
        let different = try choice("Different")
        await #expect(throws: SourceError.notFound) { try await source.restoreSeries(different, allowUnrated: true) }
        for extra in [#"<a href="/genre/mature">Mature</a>"#, #"<meta name="keywords" content="Action, Adult">"#] {
            let restricted = DirectSource(provider: .oneManga, transport: HTMLRestoreFixture(extra: extra))
            await #expect(throws: RestoreCheck.adult) { try await restricted.restoreSeries(title, allowUnrated: true) }
        }
    }
}
