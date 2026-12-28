import Foundation
import Testing
@testable import EggikuBackup

private func item(_ source: AndroidCatalog, _ path: String, tags: [String] = []) -> AndroidTitle {
    AndroidTitle(source: source.rawValue, url: path, title: "Sample", genres: tags)
}

@Test func restoreKeepsTheSourceAndNeverMergesEqualSlugs() {
    var backup = AndroidBackup()
    for catalog in AndroidCatalog.allCases { backup.sourceNames[catalog.rawValue] = catalog.name }
    backup.titles = [
        item(.oneManga, "/manga/book"), item(.asuraScans, "/series/book"),
        item(.mangaDemon, "/manga/book"), item(.atsumaru, "/manga/book/older-slug"),
        item(.oneManga, "/manga/book"), item(.atsumaru, "adult", tags: ["Content rating: Erotica"]),
    ]
    let choices = BackupChoices(backup)
    #expect(choices.titles.count == 4)
    #expect(Set(choices.titles.map(\.id)).count == 4)
    #expect(choices.titles.allSatisfy { $0.seriesID == "book" })
    #expect(choices.adult == 1 && choices.unreadable == 1)
}

@Test func mismatchOrExternalAddressIsNeverImported() {
    var backup = AndroidBackup()
    backup.sourceNames[AndroidCatalog.oneManga.rawValue] = "Atsumaru"
    backup.sourceNames[AndroidCatalog.asuraScans.rawValue] = "Asura Scans"
    backup.titles = [
        item(.oneManga, "/manga/book"), item(.asuraScans, "https://example.invalid/series/book"),
        item(.asuraScans, "/series/.."), item(.asuraScans, "/series/a%2Fb"),
    ]
    let choices = BackupChoices(backup)
    #expect(choices.titles.isEmpty && choices.otherSource == 1 && choices.unreadable == 3)
}

@Test func restoreRequiresKnownSourceNamesAndIDs() {
    for catalog in AndroidCatalog.allCases {
        #expect(AndroidCatalog(source: catalog.rawValue, label: catalog.name + " (EN)") == catalog)
        #expect(AndroidCatalog(source: catalog.rawValue, label: catalog.name + " NSFW") == nil)
        #expect(AndroidCatalog(source: -1, label: catalog.name) == nil)
    }
}

@Test func progressUsesNativeChapterKeys() {
    #expect(AndroidCatalog.asuraScans.chapterID("/series/book/chapter/12.5", seriesID: "book") == "book/12.5")
    #expect(AndroidCatalog.oneManga.chapterID("/book/chapter-10", seriesID: "book") == "book/10")
    #expect(AndroidCatalog.mangaDemon.chapterID("/chaptered.php?manga=123&chapter=5", seriesID: "book") == "123/5")
    #expect(AndroidCatalog.atsumaru.chapterID("bk/ch", seriesID: "bk") == "bk/ch")
    #expect(AndroidCatalog.atsumaru.chapterID("other/ch", seriesID: "bk") == nil)
    #expect(AndroidCatalog.oneManga.chapterID("/elsewhere/chapter-10", seriesID: "book") == nil)
}
