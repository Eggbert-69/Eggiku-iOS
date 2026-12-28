import Foundation
import Testing
@testable import EggikuBackup

private let one = "11111111-2222-3333-4444-555555555555"
private let ch = "aaaaaaaa-2222-3333-4444-555555555555"

private func manga(_ source: Int64, _ url: String, _ title: String, tags: [String] = [], favorite: Bool? = nil, categories: [Int64] = []) -> [UInt8] {
    var m = WireWriter()
    m.number(1, source); m.text(2, url); m.text(3, title)
    tags.forEach { m.text(7, $0) }
    var c = WireWriter()
    c.text(1, "/chapter/\(ch)"); c.text(2, "Ch.1"); c.number(4, 1); c.number(6, 4); c.number(11, 1_760_000_000); c.number(12, 3); c.float(9, 1)
    m.data(16, c.bytes)
    categories.forEach { m.number(17, $0) }
    if let favorite { m.number(100, favorite ? 1 : 0) }
    var h = WireWriter()
    h.text(1, "/chapter/\(ch)"); h.number(2, 1_760_000_123_000); h.number(3, 240_000)
    m.data(104, h.bytes)
    m.number(109, 7); m.number(1102, 4)
    m.text(1100, "something newer than this app")
    return m.bytes
}
private func backup(_ mangas: [[UInt8]], sources: [(Int64, String)]) -> Data {
    var b = WireWriter()
    mangas.forEach { b.data(1, $0) }
    var c = WireWriter(); c.text(1, "Up next"); c.number(2, 2)
    b.data(2, c.bytes)
    for (id, name) in sources { var s = WireWriter(); s.text(1, name); s.number(2, id); b.data(101, s.bytes) }
    return Data(b.bytes)
}

@Test func readsAnAndroidTitle() throws {
    let read = try AndroidBackup(data: backup([manga(AndroidMangaDex.source, "/manga/\(one)", "Lanterns", categories: [2])], sources: [(AndroidMangaDex.source, "MangaDex")]))
    let title = try #require(read.titles.first)
    #expect(title.favorite && title.version == 7 && title.categories == [2])
    #expect(title.chapters == [AndroidChapter(url: "/chapter/\(ch)", name: "Ch.1", read: true, lastPageRead: 4, changedAt: Date(timeIntervalSince1970: 1_760_000_000), version: 3, number: "1")])
    #expect(title.history["/chapter/\(ch)"] == Date(timeIntervalSince1970: 1_760_000_123))
    #expect(title.durations == ["/chapter/\(ch)": 240] && title.rating == 4)
    let choices = BackupChoices(read)
    #expect(choices.titles.map(\.id) == [one] && choices.titles[0].categories == ["Up next"] && choices.titles[0].readCount == 1)
}

@Test func offersOnlyTitlesItCanBeSureOf() throws {
    let dex = AndroidMangaDex.source
    let read = try AndroidBackup(data: backup([
        manga(dex, "/manga/\(one)", "Good"), manga(dex, "/manga/\(one)", "Good again"), manga(dex, "/manga/not-an-id", "Broken"),
        manga(dex, "/manga/21111111-2222-3333-4444-555555555555", "Adult", tags: ["Content rating: Erotica"]),
        manga(dex, "/manga/31111111-2222-3333-4444-555555555555", "Only read", favorite: false),
        manga(5, "/a", "Named, other"), manga(6, "/b", "Blank name"), manga(7, "/c", "No entry")
    ], sources: [(dex, "MangaDex"), (5, "Somewhere"), (6, " ")]))
    let choices = BackupChoices(read)
    #expect(choices.titles.map(\.title) == ["Good"])
    #expect(choices.adult == 1 && choices.notInLibrary == 1 && choices.otherSource == 1 && choices.unnamedSource == 2 && choices.unreadable == 2)
}

@Test func namesTheSourcesItLeavesOutAndKeepsEveryCategory() throws {
    var read = try AndroidBackup(data: backup([
        manga(5, "/a", "A"), manga(8, "/b", "B"), manga(8, "/c", "C"), manga(8, "/d", "Only read", favorite: false)
    ], sources: [(5, "Somewhere"), (8, "Elsewhere")]))
    read.categories = [3: "Zebra", 1: "Up next", 2: "Apple"]
    let choices = BackupChoices(read)
    #expect(choices.missingSources.map(\.name) == ["Elsewhere", "Somewhere"] && choices.missingSources.map(\.count) == [2, 1])
    #expect(choices.categories == ["Up next", "Apple", "Zebra"])
}

@Test func anUnnamedMangaDexIsNotGuessed() throws {
    let read = try AndroidBackup(data: backup([manga(AndroidMangaDex.source, "/manga/\(one)", "Good")], sources: []))
    #expect(BackupChoices(read).titles.isEmpty && BackupChoices(read).unnamedSource == 1)
}

@Test func damagedBackupsFailWithoutCrashing() throws {
    let good = backup([manga(AndroidMangaDex.source, "/manga/\(one)", "Lanterns")], sources: [(1, "x")])
    for index in good.indices { var broken = good; broken[index] = 0xff; _ = try? AndroidBackup(data: broken) }
    for length in 0..<good.count { _ = try? AndroidBackup(data: good.prefix(length)) }
    #expect(throws: BackupError.damaged) { try AndroidBackup(data: good.prefix(20)) }
}
