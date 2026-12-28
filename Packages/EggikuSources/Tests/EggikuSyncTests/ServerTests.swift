import EggikuSourceAPI
import Foundation
import Testing
@testable import EggikuBackup
@testable import EggikuSync
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private struct Web: HTTPTransport {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await URLSession.shared.data(for: request)
        return (data, response as! HTTPURLResponse)
    }
}

private struct Fake: HTTPTransport {
    var status = 200
    var body = Data()
    var headers: [String: String] = [:]
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!)
    }
}

private let server = ProcessInfo.processInfo.environment["EGGIKU_SYNC_SERVER"].flatMap(URL.init(string:))
private let chosen = "11111111-2222-3333-4444-555555555555"
private let chosenKey = AndroidMangaDex.key(seriesID: chosen)
private func chapterURL(_ number: Int) -> String { "/chapter/0000000\(number)-2222-3333-4444-555555555555" }

/// A made-up Android library: 400 titles from several sources, with settings and details this app doesn't know.
private func androidLibrary(read: Int = 1, version: Int64 = 5, time: Int64 = 1_760_000_000) -> Data {
    var library = WireWriter()
    func title(_ source: Int64, _ url: String, _ name: String, chapters: Int) {
        var m = WireWriter()
        m.number(1, source); m.text(2, url); m.text(3, name); m.text(5, "Writer \(name)"); m.text(7, "Action"); m.number(13, 1_700_000_000_000)
        for number in 1...chapters {
            var c = WireWriter()
            c.text(1, url.hasSuffix(chosen) ? chapterURL(number) : "\(url)/\(number)"); c.text(2, "Ch.\(number)"); c.text(3, "Group")
            if number <= read { c.number(4, 1) }
            c.number(8, 1_700_000_000_000); c.float(9, Float(number)); c.number(10, Int64(number)); c.number(11, time); c.number(12, version)
            m.data(16, c.bytes)
        }
        m.number(17, 1); m.number(106, time); m.number(109, 9); m.text(110, "My note"); m.number(1102, 4)
        library.data(1, m.bytes)
    }
    title(AndroidMangaDex.source, "/manga/\(chosen)", "Chosen", chapters: 4)
    for index in 0..<399 { title(index % 2 == 0 ? AndroidMangaDex.source : 77, "/manga/other-\(index)", "Other \(index)", chapters: 2) }
    var category = WireWriter(); category.text(1, "Up next"); category.number(2, 1); category.number(3, 50)
    library.data(2, category.bytes)
    for (id, name) in [(AndroidMangaDex.source, "MangaDex"), (Int64(77), "Elsewhere")] {
        var s = WireWriter(); s.text(1, name); s.number(2, id)
        library.data(101, s.bytes)
    }
    var setting = WireWriter(); setting.text(1, "theme"); setting.data(2, [])
    library.data(104, setting.bytes)
    return Data(library.bytes)
}

/// What Eggiku for Android does: read the whole library, then write it back with the version it read.
private struct LegacyPhone {
    var key: String
    func get() async throws -> (Data, String) {
        var request = URLRequest(url: server!.appendingPathComponent("api/sync/content"))
        request.setValue(key, forHTTPHeaderField: "X-API-Token")
        let (data, response) = try await Web().send(request)
        #expect(response.statusCode == 200)
        return (data, response.value(forHTTPHeaderField: "ETag") ?? "")
    }
    func put(_ data: Data, match: String = "") async throws -> Int {
        var request = URLRequest(url: server!.appendingPathComponent("api/sync/content"))
        request.httpMethod = "PUT"
        request.httpBody = data
        request.setValue(key, forHTTPHeaderField: "X-API-Token")
        if !match.isEmpty { request.setValue(match, forHTTPHeaderField: "If-Match") }
        return try await Web().send(request).1.statusCode
    }
}
private func client(_ key: String) -> SyncYomiClient { SyncYomiClient(address: server!, key: key, deviceID: "test-phone", transport: Web()) }
private func finished(_ number: Int, version: Int64, time: Double = 1_760_000_500) -> SyncChange {
    SyncChange(chapterURL: chapterURL(number), mark: SyncMark(place: SyncPlace(page: 0, finished: true), at: Date(timeIntervalSince1970: time)), version: version)
}
/// Every title as raw fields, so details this app doesn't know are compared too.
private func rawTitles(_ data: Data) throws -> [String: [String]] {
    var all: [String: [String]] = [:]
    try WireReader.each(ArraySlice(data)) { field in
        guard field.number == 1 else { return }
        let key = try AndroidTitle(field.bytes, headOnly: true).key
        var parts: [String] = []
        try WireReader.each(field.bytes) { parts.append("\($0.number):\($0.value):\(Array($0.bytes).sorted())") }
        all[key] = parts.sorted()
    }
    return all
}

@Suite(.enabled(if: server != nil)) struct RealServerTests {
    @Test func theServerIsAccepted() async throws { try await client("fixture-check").check() }

    @Test func aWrongKeyIsRefused() async {
        await #expect(throws: SyncProblem.signIn) { try await client("wrong").check() }
        await #expect(throws: SyncProblem.signIn) { try await client("wrong").fetch([chosenKey]) }
    }

    @Test func oneTitleSyncsAndNothingElseChanges() async throws {
        let key = "fixture-selective", android = LegacyPhone(key: "fixture-selective")
        #expect(try await android.put(androidLibrary()) == 200)
        let before = try rawTitles(androidLibrary())

        let fetched = try await client(key).fetch([chosenKey])
        #expect(fetched.titles.map(\.key) == [chosenKey])
        let title = try #require(fetched.titles.first)
        #expect(title.chapters.count == 4 && title.version == 9)

        let answer = try await client(key).push([chosenKey: (title, [finished(2, version: 6)])])
        #expect(answer.titles.allSatisfy { $0.key == chosenKey })

        // The older sync used by Android still sees everything, plus the one change.
        let (after, _) = try await android.get()
        let raw = try rawTitles(after)
        #expect(raw.count == 400)
        var changed: [String] = []
        for (name, fields) in before where raw[name] != fields { changed.append(name) }
        print("COMPAT titles whose stored details differ after one push: \(changed.count) of 400")
        #expect(changed == [chosenKey])
        let backup = try AndroidBackup(data: after)
        let mine = try #require(backup.titles.first { $0.key == chosenKey })
        #expect(mine.title == "Chosen" && mine.version == 9 && mine.categories.count == 1)
        #expect(mine.chapters.filter(\.read).map(\.url).sorted() == [chapterURL(1), chapterURL(2)])
        let chapter = try #require(mine.chapters.first { $0.url == chapterURL(2) })
        #expect(chapter.version == 6 && chapter.name == "Ch.2")
        #expect(mine.history[chapterURL(2)] == Date(timeIntervalSince1970: 1_760_000_500))
        #expect(backup.sourceNames == [AndroidMangaDex.source: "MangaDex", 77: "Elsewhere"])
        var kept: [Int: Int] = [:]
        try WireReader.each(ArraySlice(after)) { kept[$0.number, default: 0] += 1 }
        #expect(kept[104] == 1 && kept[2] == 1)
        let own = try #require(raw[chosenKey])
        #expect(own.contains { $0.hasPrefix("1102:4:") } && own.contains { $0.hasPrefix("110:") })
    }

    /// Reading times are only ever taken from sync, never sent. This checks that sending progress leaves Android's own times whole.
    @Test func sendingProgressKeepsAndroidReadingTimes() async throws {
        let key = "fixture-times", android = LegacyPhone(key: "fixture-times")
        var all = WireWriter(), m = WireWriter(), source = WireWriter()
        m.number(1, AndroidMangaDex.source); m.text(2, "/manga/\(chosen)"); m.text(3, "Chosen")
        for number in 1...3 {
            var c = WireWriter(), h = WireWriter()
            c.text(1, chapterURL(number)); c.text(2, "Ch.\(number)"); c.number(11, 1_760_000_000); c.number(12, 5)
            h.text(1, chapterURL(number)); h.number(2, 1_760_000_000_000); h.number(3, Int64(number) * 100_000)
            m.data(16, c.bytes); m.data(104, h.bytes)
        }
        m.number(106, 1_760_000_000); m.number(109, 9)
        all.data(1, m.bytes)
        source.text(1, "MangaDex"); source.number(2, AndroidMangaDex.source)
        all.data(101, source.bytes)
        #expect(try await android.put(Data(all.bytes)) == 200)
        let title = try #require(try await client(key).fetch([chosenKey]).titles.first)
        let times = [chapterURL(1): 100.0, chapterURL(2): 200, chapterURL(3): 300]
        #expect(title.durations == times)
        for version in [6, 7] as [Int64] { _ = try await client(key).push([chosenKey: (title, [finished(2, version: version)])]) }
        let after = try AndroidBackup(data: try await android.get().0)
        #expect(after.titles.first { $0.key == chosenKey }?.durations == times)
        #expect(after.titles.first { $0.key == chosenKey }?.chapters.first { $0.url == chapterURL(2) }?.read == true)
    }

    @Test func changesFromAndroidArrive() async throws {
        let key = "fixture-arrive", android = LegacyPhone(key: "fixture-arrive")
        #expect(try await android.put(androidLibrary()) == 200)
        let first = try #require(try await client(key).fetch([chosenKey]).titles.first)
        _ = try await client(key).push([chosenKey: (first, [finished(2, version: 6)])])
        let (_, tag) = try await android.get()
        #expect(try await android.put(androidLibrary(read: 3, version: 8, time: 1_760_001_000), match: tag) == 200)
        let again = try #require(try await client(key).fetch([chosenKey]).titles.first)
        #expect(again.chapters.filter(\.read).count == 3 && again.chapters.allSatisfy { $0.version == 8 })
    }

    @Test func androidCannotOverwriteWithAnOldCopy() async throws {
        let key = "fixture-race", android = LegacyPhone(key: "fixture-race")
        #expect(try await android.put(androidLibrary()) == 200)
        let (_, tag) = try await android.get()
        let title = try #require(try await client(key).fetch([chosenKey]).titles.first)
        _ = try await client(key).push([chosenKey: (title, [finished(4, version: 6)])])
        #expect(try await android.put(androidLibrary(), match: tag) == 412)
        #expect(try await client(key).fetch([chosenKey]).titles.first?.chapters.first { $0.url == chapterURL(4) }?.read == true)
    }

    @Test func anOldChangeFromThisPhoneLoses() async throws {
        let key = "fixture-stale", android = LegacyPhone(key: "fixture-stale")
        #expect(try await android.put(androidLibrary(read: 0, version: 9)) == 200)
        let title = try #require(try await client(key).fetch([chosenKey]).titles.first)
        let answer = try await client(key).push([chosenKey: (title, [finished(1, version: 6)])])
        let back = try #require(answer.titles.first?.chapters.first { $0.url == chapterURL(1) })
        #expect(!back.read && back.version == 9)
    }

    @Test func sendingTwiceChangesNothingMore() async throws {
        let key = "fixture-retry", android = LegacyPhone(key: "fixture-retry")
        #expect(try await android.put(androidLibrary()) == 200)
        let title = try #require(try await client(key).fetch([chosenKey]).titles.first)
        _ = try await client(key).push([chosenKey: (title, [finished(3, version: 6)])])
        let (first, _) = try await android.get()
        _ = try await client(key).push([chosenKey: (title, [finished(3, version: 6)])])
        let (second, _) = try await android.get()
        #expect(try rawTitles(first) == rawTitles(second))
    }

    @Test func aTitleDeletedElsewhereStaysDeleted() async throws {
        let key = "fixture-deleted", android = LegacyPhone(key: "fixture-deleted")
        #expect(try await android.put(androidLibrary()) == 200)
        let title = try #require(try await client(key).fetch([chosenKey]).titles.first)
        var request = URLRequest(url: server!.appendingPathComponent("api/sync/v2/deletions"))
        request.httpMethod = "POST"
        request.setValue(key, forHTTPHeaderField: "X-API-Token")
        request.setValue("other-phone", forHTTPHeaderField: "X-Device-ID")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["items": [["kind": "manga", "key": chosenKey, "at": 1_760_000_900]]])
        #expect(try await Web().send(request).1.statusCode == 200)
        #expect(try await client(key).fetch([chosenKey]).titles.isEmpty)
        let answer = try await client(key).push([chosenKey: (title, [finished(2, version: 6)])])
        #expect(answer.titles.isEmpty && answer.deletedTitles == [chosenKey])
        #expect(try await client(key).fetch([chosenKey]).titles.isEmpty)
    }

    @Test func markingUnreadReachesAndroid() async throws {
        let key = "fixture-unread", android = LegacyPhone(key: "fixture-unread")
        #expect(try await android.put(androidLibrary(read: 2)) == 200)
        let title = try #require(try await client(key).fetch([chosenKey]).titles.first)
        let there = try #require(title.chapters.first { $0.url == chapterURL(2) })
        let phone = SyncMark(place: SyncPlace(page: 0, finished: false), at: Date(timeIntervalSince1970: 1_760_000_800))
        guard case .send(let mark, let version) = SyncRules.step(phone: phone, shared: there, agreed: SyncPlace(page: 0, finished: true)) else { Issue.record("not sent"); return }
        _ = try await client(key).push([chosenKey: (title, [SyncChange(chapterURL: there.url, mark: mark, version: version)])])
        let after = try AndroidBackup(data: try await android.get().0)
        let mine = try #require(after.titles.first { $0.key == chosenKey })
        #expect(mine.chapters.filter(\.read).map(\.url) == [chapterURL(1)])
    }

    @Test func anEmptyServerGivesNothing() async throws {
        let answer = try await client("fixture-empty").fetch([chosenKey])
        #expect(answer.titles.isEmpty && answer.deletedTitles.isEmpty)
    }
}

struct UnsafeServerTests {
    private func client(_ fake: Fake) -> SyncYomiClient {
        SyncYomiClient(address: URL(string: "https://example.invalid")!, key: "k", deviceID: "d", transport: fake)
    }

    @Test func serversWithoutTheProtectionsAreRefused() async {
        await #expect(throws: SyncProblem.unsupported) { try await client(Fake(status: 404)).check() }
        let old = Data(#"{"version":2,"features":["parts"],"knownFields":{"kinds":["manga","chapter","history"]}}"#.utf8)
        await #expect(throws: SyncProblem.unsupported) { try await client(Fake(body: old)).check() }
    }

    @Test func aWholeLibraryIsNeverRead() async {
        await #expect(throws: SyncProblem.unsupported) { try await client(Fake(body: androidLibrary())).fetch([chosenKey]) }
    }

    @Test func aSignInPageIsNotSuccess() async {
        await #expect(throws: SyncProblem.signIn) { try await client(Fake(body: Data("<html>".utf8), headers: ["Content-Type": "text/html"])).fetch([chosenKey]) }
    }
}
