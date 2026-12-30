import EggikuBackup
import EggikuFiles
import EggikuSourceAPI
import EggikuSuwayomi
import EggikuSync
import Foundation
import Testing
import UIKit
@testable import Eggiku

private let one = "11111111-2222-3333-4444-555555555555"
private let two = "21111111-2222-3333-4444-555555555555"
private func chapterID(_ number: Int) -> String { "0000000\(number)-2222-3333-4444-555555555555" }
private func temporary() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }
private func day(_ number: Double) -> Date { Date(timeIntervalSince1970: 1_760_000_000 + number * 86_400) }
private func series(_ id: String, _ rating: ContentRating = .safe, source: String = "mangadex") -> Series {
    Series(id: id, sourceID: source, title: "Title \(id.prefix(1))", rating: rating)
}

/// Stands in for MangaDex. `two` is adult there, whatever a backup says.
private nonisolated struct FakeDex: ComicSource {
    let id = "mangadex", name = "MangaDex"
    var isOffline = false
    func search(_ query: SearchQuery, page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func latest(page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func popular(page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func series(id: String) async throws -> Series {
        if isOffline { throw SourceError.offline }
        return Series(id: id, sourceID: "mangadex", title: "Title", rating: id.hasPrefix("2") ? .erotica : .safe)
    }
    func chapters(seriesID: String) async throws -> [Chapter] {
        (1...4).reversed().map { Chapter(id: "0000000\($0)-2222-3333-4444-555555555555", seriesID: seriesID, number: "\($0)", pageCount: 12) }
    }
    func pages(chapterID: String) async throws -> PageSet { throw SourceError.noPages }
    func reportImage(_ report: ImageReport) async {}
}

/// One title the way Eggiku for Android writes it.
private func androidTitle(_ id: String, read: [Int], page: [Int: Int] = [:], at time: Date = day(1), version: Int64 = 5) -> [UInt8] {
    var title = WireWriter()
    title.number(1, AndroidMangaDex.source); title.text(2, "/manga/\(id)"); title.text(3, "Title")
    for number in 1...4 {
        var chapter = WireWriter()
        chapter.text(1, "/chapter/\(chapterID(number))"); chapter.text(2, "Ch.\(number)")
        if read.contains(number) { chapter.number(4, 1) }
        if let page = page[number] { chapter.number(6, Int64(page)) }
        chapter.number(11, Int64(time.timeIntervalSince1970)); chapter.number(12, version)
        title.data(16, chapter.bytes)
    }
    title.number(17, 1); title.number(109, 9)
    return title.bytes
}
private func library(_ titles: [[UInt8]]) -> Data {
    var all = WireWriter()
    titles.forEach { all.data(1, $0) }
    var category = WireWriter(); category.text(1, "Up next"); category.number(2, 1)
    all.data(2, category.bytes)
    var source = WireWriter(); source.text(1, "MangaDex"); source.number(2, AndroidMangaDex.source)
    all.data(101, source.bytes)
    return Data(all.bytes)
}

@MainActor struct RestoreTests {
    private func open(_ data: Data) async throws -> BackupRestore {
        let file = temporary()
        try data.write(to: file)
        let restore = BackupRestore()
        await restore.open(file)
        #expect(try Data(contentsOf: file) == data)
        return restore
    }

    @Test func onlyPickedSafeSeriesArriveAndNothingIsLost() async throws {
        let store = LibraryStore(folder: temporary(), sources: SourceRegistry(all: [FakeDex()]))
        await store.add(series(one))
        // Newer here than in the backup, and finished here though not there.
        #expect(await store.mark(ReadMark(page: 9, pageCount: 12, updatedAt: day(5)), chapter: Chapter(id: chapterID(2), seriesID: one), series: series(one)))
        #expect(await store.mark(ReadMark(page: 11, pageCount: 12, finished: true, updatedAt: day(0)), chapter: Chapter(id: chapterID(3), seriesID: one), series: series(one)))

        let restore = try await open(library([androidTitle(one, read: [1], page: [2: 3, 3: 4]), androidTitle(two, read: [1])]))
        let choices = try #require(restore.choices)
        // Everything that matched starts selected, and nothing is added until you say so.
        #expect(choices.titles.count == 2 && restore.picked == [one, two] && store.entries.count == 1)
        restore.pick([one, two], false)
        await restore.restorePicked(into: store)
        #expect(store.entries.count == 1)

        restore.pick([one, two], true)
        await restore.restorePicked(into: store)
        #expect(restore.results[one] == .restored && restore.results[two] == .skipped("Not confirmed safe"))
        #expect(store.entries.map(\.series.id) == [one])
        #expect(store.entries[0].categories == ["Favorites", "Up next"])
        let marks = try #require(store.records[series(one).key]?.marks)
        #expect(marks[chapterID(1)]?.finished == true && marks[chapterID(2)]?.page == 9 && marks[chapterID(3)]?.finished == true && marks[chapterID(4)] == nil)
        #expect(store.news.isEmpty)
    }

    @Test func aWholeLibraryArrivesAtOnce() async throws {
        let folder = temporary()
        let ids = (0..<230).map { String(format: "%08d-2222-3333-4444-555555555555", 10_000_000 + $0) }
        let restore = try await open(library(ids.map { androidTitle($0, read: [1]) } + [androidTitle(two, read: [1])]))
        #expect(restore.picked.count == 231)

        // Losing the connection keeps your choices, so a second try carries on.
        let offline = LibraryStore(folder: temporary(), sources: SourceRegistry(all: [FakeDex(isOffline: true)]))
        await restore.restorePicked(into: offline)
        #expect(offline.entries.isEmpty && restore.picked.count == 231 && restore.restoredCount == 0)

        let store = LibraryStore(folder: folder, sources: SourceRegistry(all: [FakeDex()]))
        await restore.restorePicked(into: store)
        #expect(store.entries.count == 230 && restore.restoredCount == 230 && restore.picked.isEmpty)
        #expect(restore.results[two] == .skipped("Not confirmed safe"))

        // Chapter lists follow, and a restart picks up any that are missing.
        let later = LibraryStore(folder: folder, sources: SourceRegistry(all: [FakeDex()]))
        await later.load()
        #expect(later.entries.count == 230 && later.entries.allSatisfy { $0.total == 0 })
        await later.fetchMissing()
        #expect(later.entries.allSatisfy { $0.total == 4 && $0.read == 1 } && later.news.isEmpty && later.awaitingChapters == 0)
    }

    @Test func aBadFileChangesNothing() async throws {
        let restore = try await open(Data("not a backup".utf8))
        #expect(restore.choices == nil && restore.problem != nil)
    }

    @Test func packedBackupsOpen() throws {
        let packed = try #require(Data(base64Encoded: "H4sIAAAAAAAAA0tNT8/MLlUoSS0uUUgdZdOMDQCkvQ3caAEAAA=="))
        #expect(try Gzip.unpack(packed) == Data(String(repeating: "eggiku test ", count: 30).utf8))
        #expect(throws: (any Error).self) { try Gzip.unpack(packed, limit: 100) }
        for length in 2..<packed.count { _ = try? Gzip.unpack(packed.prefix(length)) }
    }
}

/// Answers like SyncYomi's v2 protocol. The real server's code is used in the package tests.
private actor FakeSync: HTTPTransport {
    private(set) var asked = 0
    private(set) var pushed: [AndroidTitle] = []
    private var titles: [String: [UInt8]] = [:]
    private var offline = false

    func hold(_ id: String, _ title: [UInt8]?) { titles[id] = title }
    func goOffline(_ value: Bool) { offline = value }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        asked += 1
        if offline { throw SourceError.offline }
        var headers = ["Content-Type": "application/octet-stream"]
        var body = Data(#"{"version":2,"features":["parts","known-fields","keeps-unstated-lists"],"knownFields":{"kinds":["manga","chapter","history"]}}"#.utf8)
        if request.httpMethod == "POST" {
            let sent = try AndroidBackup(data: request.httpBody ?? Data())
            pushed += sent.titles
            headers["X-Sync-Part"] = request.value(forHTTPHeaderField: "X-Sync-Part")
            var answer = WireWriter()
            // A push is accepted as sent.
            if sent.titles.isEmpty { titles.values.forEach { answer.data(1, $0) } }
            body = Data(answer.bytes)
        }
        return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!)
    }
}

@MainActor struct SyncTests {
    private func make() async -> (LibraryStore, SyncStore, FakeSync) {
        let store = LibraryStore(folder: temporary(), sources: SourceRegistry(all: [FakeDex()]))
        await store.add(series(one))
        let fake = FakeSync()
        let sync = SyncStore(library: store, folder: temporary(), secrets: MemorySecrets(), defaults: UserDefaults(suiteName: UUID().uuidString)!, transport: fake)
        return (store, sync, fake)
    }
    private func read(_ store: LibraryStore, _ number: Int, page: Int = 0, finished: Bool = false, at time: Date) async {
        #expect(await store.mark(ReadMark(page: page, pageCount: 12, finished: finished, updatedAt: time), chapter: Chapter(id: chapterID(number), seriesID: one), series: series(one)))
    }

    @Test func nothingIsSentUntilTurnedOn() async {
        let (store, sync, fake) = await make()
        await sync.sync(asked: true)
        #expect(await fake.asked == 0)
        // Saved as safe here, but only what MangaDex confirms takes part.
        await store.add(series(two))
        await sync.turnOn(address: "sync.example.com", key: "fixture")
        #expect(sync.isOn && sync.included == [one] && sync.notes[two] != nil)
        #expect(await fake.pushed.isEmpty)
        #expect(store.entries.count == 2)
    }

    @Test func newerProgressMovesBothWays() async throws {
        let (store, sync, fake) = await make()
        await read(store, 1, page: 5, at: day(3))
        await read(store, 2, page: 5, at: day(0))
        await fake.hold(one, androidTitle(one, read: [2, 3], at: day(1)))
        await fake.hold(two, androidTitle(two, read: [1], at: day(1)))
        await sync.turnOn(address: "sync.example.com", key: "fixture")
        #expect(sync.problem == nil && sync.lastSync != nil)
        let marks = try #require(store.records[series(one).key]?.marks)
        #expect(marks[chapterID(1)]?.page == 5 && marks[chapterID(2)]?.finished == true && marks[chapterID(3)]?.finished == true)
        let sent = await fake.pushed
        #expect(sent.map(\.url) == ["/manga/\(one)"])
        #expect(sent.first?.chapters.map(\.url) == ["/chapter/\(chapterID(1))"] && sent.first?.chapters.first?.lastPageRead == 5 && sent.first?.chapters.first?.version == 6)
        #expect(store.entries.count == 1)

        // Already agreed, so an Android change made for another reason can't undo it.
        await fake.hold(one, androidTitle(one, read: [2, 3], page: [1: 5], at: day(9), version: 9))
        await read(store, 1, page: 8, at: day(4))
        await sync.sync(asked: true)
        #expect(store.records[series(one).key]?.marks[chapterID(1)]?.page == 8)
        #expect(await fake.pushed.last?.chapters.first?.version == 10)
    }

    @Test func theWholeLibrarySyncsByItself() async throws {
        let (store, sync, fake) = await make()
        let ids = (0..<60).map { String(format: "%08d-2222-3333-4444-555555555555", 10_000_000 + $0) }
        for id in ids { await store.add(series(id)) }
        for id in [one] + ids { await fake.hold(id, androidTitle(id, read: [1], at: day(1))) }
        await sync.turnOn(address: "sync.example.com", key: "fixture")
        #expect(sync.problem == nil && sync.included == Set([one] + ids) && sync.notes.isEmpty)
        for id in [one] + ids { #expect(store.records[series(id).key]?.marks[chapterID(1)]?.finished == true) }
        #expect(await fake.pushed.isEmpty)

        // One added later joins without being asked.
        let later = "10000099-2222-3333-4444-555555555555"
        await store.add(series(later))
        await sync.sync()
        #expect(sync.included.contains(later) && sync.notes == [later: "Not in your synced Android library yet"])

        // Reading one series only asks about that one: a check, a look and a send.
        await read(store, 2, page: 5, at: day(3))
        let asked = await fake.asked
        await sync.sync(only: [one])
        #expect(await fake.asked - asked == 3)
        #expect(await fake.pushed.map(\.url) == ["/manga/\(one)"])
        #expect(sync.notes.count == 1 && store.entries.count == 62)
    }

    @Test func aTitleMissingThereStaysHere() async {
        let (store, sync, fake) = await make()
        await read(store, 1, page: 5, at: day(3))
        await fake.hold(one, androidTitle(one, read: []))
        await sync.turnOn(address: "sync.example.com", key: "fixture")
        let before = await fake.pushed.count
        await fake.hold(one, nil)
        await read(store, 1, page: 7, at: day(4))
        await sync.sync(asked: true)
        #expect(sync.notes[one] == "No longer in your synced Android library")
        #expect(store.entries.count == 1 && store.records[series(one).key]?.marks[chapterID(1)]?.page == 7)
        #expect(await fake.pushed.count == before)
    }

    @Test func offlineKeepsProgressAndRetries() async {
        let (store, sync, fake) = await make()
        await fake.hold(one, androidTitle(one, read: []))
        await sync.turnOn(address: "sync.example.com", key: "fixture")
        await fake.goOffline(true)
        await read(store, 1, page: 5, at: day(3))
        await sync.sync()
        #expect(sync.problem != nil && store.records[series(one).key]?.marks[chapterID(1)]?.page == 5)
        let tries = await fake.asked
        // Too soon to try again without being asked.
        await sync.sync()
        #expect(await fake.asked == tries)
        await fake.goOffline(false)
        await sync.sync(asked: true)
        #expect(sync.problem == nil)
        #expect(await fake.pushed.count == 1)
    }

    @Test func aNewServerNeedsItsOwnKey() async {
        let (_, sync, fake) = await make()
        await sync.turnOn(address: "sync.example.com", key: "fixture")
        sync.turnOff()
        let asked = await fake.asked
        await sync.turnOn(address: "other.example.com", key: "")
        #expect(!sync.isOn && sync.problem != nil)
        #expect(await fake.asked == asked)
        // The same server remembers it.
        await sync.turnOn(address: "sync.example.com", key: "")
        #expect(sync.isOn && sync.included == [one])
        sync.turnOff()
        await sync.turnOn(address: "other.example.com", key: "second")
        #expect(sync.isOn && sync.included == [one])
    }

    @Test func aNewPhoneAsksForTheKeyInsteadOfSayingItsOn() async {
        // What iPhone's own transfer leaves behind: every setting, and no keys.
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        defaults.set(true, forKey: "sync.on")
        defaults.set("https://sync.example.com", forKey: "sync.address")
        let store = LibraryStore(folder: temporary(), sources: SourceRegistry(all: [FakeDex()])), fake = FakeSync(), secrets = MemorySecrets()
        let sync = SyncStore(library: store, folder: temporary(), secrets: secrets, defaults: defaults, transport: fake)
        #expect(sync.needsKey)
        await sync.sync(asked: true)
        #expect(await fake.asked == 0)
        #expect(sync.needsKey && sync.lastSync == nil)
        await sync.turnOn(address: sync.address, key: "fixture")
        #expect(sync.isOn && !sync.needsKey && sync.problem == nil)
        #expect(secrets.read("sync-device")?.isEmpty == false)
    }

    @Test func aDamagedRecordPausesSync() async throws {
        let folder = temporary()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let damaged = Data("{\"chosen\":".utf8)
        try damaged.write(to: folder.appending(path: "sync.json"))
        let store = LibraryStore(folder: temporary(), sources: SourceRegistry(all: [FakeDex()])), fake = FakeSync()
        let sync = SyncStore(library: store, folder: folder, secrets: MemorySecrets(), defaults: UserDefaults(suiteName: UUID().uuidString)!, transport: fake)
        await sync.turnOn(address: "sync.example.com", key: "fixture")
        #expect(!sync.isOn && sync.problem != nil)
        #expect(await fake.asked == 0)
        #expect(try Data(contentsOf: folder.appending(path: "sync.json")) == damaged)
    }
}

/// Plays a Suwayomi server that refuses anyone without the right sign-in, the way the real one does.
private nonisolated final class FakeSuwayomi: URLProtocol {
    static let picture = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 60)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 60)) }
    static func configuration() -> URLSessionConfiguration {
        let setup = URLSessionConfiguration.ephemeral
        setup.protocolClasses = [FakeSuwayomi.self]
        return setup
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let host = request.url!.host()!
        let right = "Basic " + Data("me:fixture".utf8).base64EncodedString()
        let allowed = host == "open.example.com" || request.value(forHTTPHeaderField: "Authorization") == right
        var status = 200, headers = ["Content-Type": "application/json"]
        var body = Data(#"{"data":{"sources":{"nodes":[{"id":"1","name":"Everyday","lang":"en","isNsfw":false},{"id":"2","name":"Grown-up","lang":"en","isNsfw":true}]}}}"#.utf8)
        if host == "moved.example.com" { (status, headers, body) = (302, ["Location": "https://elsewhere.example.com/"], Data())
        } else if !allowed { (status, headers, body) = (404, ["WWW-Authenticate": "Basic"], Data("Not Found".utf8))
        } else if request.url!.path().hasSuffix("thumbnail") { (headers, body) = (["Content-Type": "image/png"], Self.picture) }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor @Suite(.serialized) struct HomeServerTests {
    private func make(_ defaults: UserDefaults = UserDefaults(suiteName: UUID().uuidString)!, _ secrets: MemorySecrets = MemorySecrets()) -> (HomeServer, SourceRegistry) {
        let registry = SourceRegistry(all: [DemoSource()])
        return (HomeServer(registry: registry, secrets: secrets, defaults: defaults) {
            HomeConnection(profile: $0, address: $1, username: $2, password: $3, configuration: FakeSuwayomi.configuration())
        }, registry)
    }

    @Test func signsInAndOffersOnlyWhatYouChoose() async throws {
        let defaults = UserDefaults(suiteName: UUID().uuidString)!, secrets = MemorySecrets()
        let (server, registry) = make(defaults, secrets)
        await server.signIn(address: "manga.example.com", username: "me", password: "fixture")
        #expect(server.isSignedIn && server.problem == nil && registry.home.isEmpty)
        server.sources.forEach { server.choose($0, true) }
        #expect(registry.all.map(\.name) == ["Sample comics", "Everyday"])
        for (_, value) in defaults.dictionaryRepresentation() { #expect(!"\(value)".contains("fixture")) }

        // Opening the app again keeps the same account and choices.
        let (again, kept) = make(defaults, secrets)
        #expect(again.isSignedIn && kept.home.map(\.id) == registry.home.map(\.id))
        await again.signOut()
        #expect(kept.home.isEmpty && secrets.read("home-server") == nil)
    }

    @Test(arguments: [("open.example.com", "fixture"), ("manga.example.com", "wrong"), ("moved.example.com", "fixture"), ("http://manga.example.com", "fixture")])
    func refusesUnsafeOrWrongSignIns(address: String, password: String) async {
        let secrets = MemorySecrets()
        let (server, _) = make(UserDefaults(suiteName: UUID().uuidString)!, secrets)
        await server.signIn(address: address, username: "me", password: password)
        #expect(!server.isSignedIn && server.problem != nil && secrets.read("home-server") == nil)
    }

    @Test func picturesStayWithTheirAccount() async throws {
        let connection = HomeConnection(profile: "abc", address: URL(string: "https://manga.example.com")!, username: "me", password: "fixture", configuration: FakeSuwayomi.configuration())
        HomeAccess.shared.use(connection)
        let loader = ImageLoader()
        let mine = URLRequest(url: URL(string: "eggiku-home://abc/api/v1/manga/1/thumbnail")!)
        #expect(try await loader.image(mine, width: 40).size.width > 0)
        await #expect(throws: (any Error).self) { try await loader.image(URLRequest(url: URL(string: "eggiku-home://other/api/v1/manga/1/thumbnail")!), width: 40) }
        await #expect(throws: (any Error).self) { try await loader.image(URLRequest(url: URL(string: "eggiku-home://abc/api/graphql")!), width: 40) }
        HomeAccess.shared.use(nil)
        await loader.forgetHome()
        await #expect(throws: (any Error).self) { try await loader.image(mine, width: 40) }
    }

    @Test func addressesMustBePrivateAndPlain() {
        #expect(ServerAddress.parse(" Manga.Example.com/ ")?.absoluteString == "https://manga.example.com")
        #expect(ServerAddress.parse("https://manga.example.com:8443")?.absoluteString == "https://manga.example.com:8443")
        for bad in ["", "http://a.example.com", "https://me:pw@a.example.com", "https://a.example.com/path", "https://a.example.com?x=1", "ftp://a.example.com"] {
            #expect(ServerAddress.parse(bad) == nil, "\(bad)")
        }
    }
}

/// Lists 12 pages but serves a different number.
private nonisolated struct ShortSource: ComicSource {
    let id = "demo", name = "Short"
    var counts: @Sendable () -> Int
    func search(_ query: SearchQuery, page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func latest(page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func popular(page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func series(id: String) async throws -> Series { throw SourceError.notFound }
    func chapters(seriesID: String) async throws -> [Chapter] { [] }
    func pages(chapterID: String) async throws -> PageSet {
        let all = try await DemoSource().pages(chapterID: chapterID).pages
        return PageSet(pages: Array(all.prefix(counts())), fetchedAt: .now)
    }
    func reportImage(_ report: ImageReport) async {}
}

@MainActor struct DownloadTests {
    private func finish(_ store: DownloadStore, _ chapter: Chapter) async throws -> DownloadStore.State {
        for _ in 0..<200 {
            let state = store.state(DemoSource.series(2), chapter)
            if state == .saved || state == .failed { return state }
            try await Task.sleep(for: .milliseconds(20))
        }
        return store.state(DemoSource.series(2), chapter)
    }

    @Test func aPageCountMustSettleBeforeItIsBelieved() async throws {
        let chapter = DemoSource.chapters(2)[0]
        let steady = DownloadStore(folder: temporary(), sources: SourceRegistry(all: [ShortSource { 10 }]))
        steady.download(DemoSource.series(2), [chapter])
        #expect(try await finish(steady, chapter) == .saved)
        let calls = Counter()
        let changing = DownloadStore(folder: temporary(), sources: SourceRegistry(all: [ShortSource { calls.next() }]))
        changing.download(DemoSource.series(2), [chapter])
        #expect(try await finish(changing, chapter) == .failed)
    }

    @Test func foldersInTheWrongPlaceAreNotOffered() async throws {
        let folder = temporary(), sources = SourceRegistry(all: [DemoSource()])
        let store = DownloadStore(folder: folder, sources: sources), chapter = DemoSource.chapters(2)[0]
        store.download(DemoSource.series(2), [chapter])
        #expect(try await finish(store, chapter) == .saved)
        let files = FileManager.default
        let home = try #require(files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
        try files.moveItem(at: home, to: folder.appending(path: "someone-else"))
        try files.createDirectory(at: folder.appending(path: "removed-old"), withIntermediateDirectories: true)
        let again = DownloadStore(folder: folder, sources: sources)
        await again.load()
        #expect(again.saved.isEmpty)
        #expect(!files.fileExists(atPath: folder.appending(path: "removed-old").path(percentEncoded: false)))
    }
}

private nonisolated final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 5
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@MainActor struct ReadingChoiceTests {
    private let list = (1...6).reversed().map { Chapter(id: "c\($0)", seriesID: "s2", number: "\($0)", pageCount: 12) }
    private func done(_ time: Double, byHand: Bool? = nil) -> ReadMark { ReadMark(finished: true, updatedAt: day(time), byHand: byHand) }

    @Test func markingByHandDoesNotMoveYourPlace() {
        var record = SeriesRecord(chapters: list, marks: ["c3": done(1)])
        #expect(record.next?.id == "c4")
        record.marks["c1"] = done(2, byHand: true)
        #expect(record.next?.id == "c4")
        // Chapters you've marked read are skipped.
        record.marks["c4"] = done(3, byHand: true)
        #expect(record.next?.id == "c5")
        // A chapter you're in the middle of still comes first.
        record.marks["c2"] = ReadMark(page: 4, pageCount: 12, updatedAt: day(4))
        #expect(record.next?.id == "c2")
        // With everything newer marked read, the newest opens rather than one you marked by hand.
        #expect(SeriesRecord(chapters: list, marks: ["c4": done(1), "c5": done(2, byHand: true), "c6": done(2, byHand: true)]).next?.id == "c6")
        #expect(SeriesRecord(chapters: list, marks: ["c1": done(1, byHand: true), "c2": done(2, byHand: true)]).next?.id == "c3")
        #expect(SeriesRecord(chapters: list).next?.id == "c1")
    }

    @Test func olderSavedProgressStillOpens() throws {
        let old = Data(#"{"page":3,"offset":0.5,"pageCount":12,"finished":false,"updatedAt":0}"#.utf8)
        #expect(try JSONDecoder().decode(ReadMark.self, from: old).page == 3)
    }

    @Test func chaptersCanBeMarkedBothWaysAndAreKept() async {
        let folder = temporary(), sources = SourceRegistry(all: [DemoSource()])
        let store = LibraryStore(folder: folder, sources: sources), series = DemoSource.series(2)
        let chapters = Array(DemoSource.chapters(2).suffix(3))
        await store.add(series)
        await store.setRead(true, chapters, series: series)
        await store.setRead(false, [chapters[0]], series: series)
        let again = LibraryStore(folder: folder, sources: sources)
        await again.load()
        let marks = await again.record(for: series).marks
        #expect(marks[chapters[0].id]?.finished == false && marks[chapters[0].id]?.isStarted == false)
        #expect(marks[chapters[1].id]?.finished == true && marks[chapters[2].id]?.finished == true)
    }

    @Test func aSeriesAlwaysKeepsACategory() async {
        let store = LibraryStore(folder: temporary(), sources: SourceRegistry(all: [DemoSource()])), series = DemoSource.series(2)
        await store.add(series)
        await store.setCategory(" Weekend ", true, key: series.key)
        await store.setCategory("Favorites", false, key: series.key)
        #expect(store.entry(series.key)?.categories == ["Weekend"])
        await store.setCategory("Weekend", false, key: series.key)
        #expect(store.entry(series.key)?.categories == ["Favorites"])
    }

    @Test(arguments: [true, false]) func onlyFinishedDownloadsAreTidiedAway(toTheEnd: Bool) async throws {
        let sources = SourceRegistry(all: [DemoSource()]), series = DemoSource.series(2), chapter = DemoSource.chapters(2)[5]
        let store = LibraryStore(folder: temporary(), sources: sources), downloads = DownloadStore(folder: temporary(), sources: sources)
        downloads.download(series, [chapter])
        for _ in 0..<200 where downloads.state(series, chapter) != .saved { try await Task.sleep(for: .milliseconds(20)) }
        let model = ReaderModel(series: series, chapter: chapter, library: store, downloads: downloads, savesNext: false, deletesRead: true)
        model.load()
        for _ in 0..<200 where model.pages.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        model.moved(to: PagePlace(page: toTheEnd ? 11 : 6), atEnd: toTheEnd)
        model.leave()
        for _ in 0..<(toTheEnd ? 100 : 15) where downloads.state(series, chapter) == .saved { try await Task.sleep(for: .milliseconds(20)) }
        #expect((downloads.state(series, chapter) == .saved) == !toTheEnd)
    }
}
