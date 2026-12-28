import EggikuBackup
import EggikuSourceAPI
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Eggiku

private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }
@MainActor private func open(_ place: URL) async -> LibraryStore {
    let library = LibraryStore(folder: place, sources: SourceRegistry(all: [DemoSource()]))
    await library.load()
    return library
}
private let noon = Date(timeIntervalSince1970: 1_760_000_000)
private func session(_ number: Int, _ seconds: Double, at start: Date, series: Int = 0, id: String = UUID().uuidString) -> ReadSession {
    ReadSession(id: id, chapter: "s\(series)-c\(number)", number: "\(number)", start: start, seconds: seconds)
}
/// Chapters of series 1, all marked finished long ago.
private func finished(_ numbers: ClosedRange<Int>, at date: Date = noon) -> SeriesRecord {
    var record = SeriesRecord(chapters: DemoSource.chapters(0))
    for number in numbers { record.marks["s0-c\(number)"] = ReadMark(pageCount: 12, finished: true, updatedAt: date) }
    return record
}

struct ReadClockTests {
    @Test(arguments: [120.0, 300, 600]) func itStopsWhenNothingIsTouched(idle: Double) {
        var clock = ReadClock(idle: idle)
        clock.start(noon)
        clock.ping(noon.addingTimeInterval(60))
        // Left alone for an hour, then touched again.
        clock.ping(noon.addingTimeInterval(3660))
        #expect(clock.seconds(noon.addingTimeInterval(3670)) == 60 + idle + 10)
        #expect(clock.stop(noon.addingTimeInterval(3670)) == 70 + idle)
        #expect(clock.stop(noon.addingTimeInterval(9000)) == 0)
    }

    @Test func offNeverStops() {
        var clock = ReadClock(idle: nil)
        clock.start(noon)
        #expect(clock.stop(noon.addingTimeInterval(7200)) == 7200)
    }
}

struct ReadingSummaryTests {
    private var calendar: Calendar { var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(identifier: "America/New_York")!; return calendar }

    @Test func aChapterYouSleptThroughCountsInTheTotalOnly() {
        let summary = ReadingSummary([session(1, 300, at: noon), session(2, 500, at: noon), session(3, 21_600, at: noon)], record: finished(1...3), began: .distantPast)
        #expect(summary.total == 22_400 && summary.average == 400)
        // Exactly two hours is still reading.
        #expect(ReadingSummary([session(1, 7200, at: noon)], record: finished(1...1), began: .distantPast).average == 7200)
        // Nothing to go by means no guess.
        #expect(ReadingSummary([session(3, 21_600, at: noon)], record: finished(1...3), began: .distantPast).average == nil)
        #expect(ReadingSummary([session(9, 300, at: noon)], record: finished(1...3), began: .distantPast).average == nil)
    }

    @Test func readingAgainAddsUpButDoesNotSlowYourPace() {
        let log = [session(1, 200, at: noon), session(1, 100, at: noon.addingTimeInterval(3600)), session(1, 300, at: noon.addingTimeInterval(30 * 86_400))]
        let summary = ReadingSummary(log, record: finished(1...1), began: .distantPast)
        #expect(summary.total == 600 && summary.average == 300 && summary.days.count == 2)
        #expect(summary.seconds(DemoSource.chapters(0).last!) == 600)
    }

    @Test func daysSplitAtYourOwnMidnight() {
        // 11:50 pm and 12:10 am in New York.
        let late = Date(timeIntervalSince1970: 1_760_068_200), early = late.addingTimeInterval(1200)
        let summary = ReadingSummary([session(1, 300, at: late), session(2, 400, at: early), session(3, 20, at: early)], record: finished(1...3), began: .distantPast, calendar: calendar)
        #expect(summary.days.map(\.seconds) == [400, 300])
        #expect(summary.days.map(\.chapters) == ["Chapter 2", "Chapter 1"])
    }

    @Test func oneSkimmedChapterDoesNotStretchTheRange() {
        #expect(ReadingSummary.words(Set((333...371).map(Double.init) + [136])) == "Chapters 333 to 371")
        #expect(ReadingSummary.words([75, 81, 87, 92, 103, 116, 117]) == "Chapters 75 to 117")
        #expect(ReadingSummary.words([1, 2, 3, 60]) == "Chapters 1 to 3")
        #expect(ReadingSummary.words([71, 1]) == "Chapters 1 and 71")
        #expect(ReadingSummary.words([6.5]) == "Chapter 6.5")
        #expect(ReadingSummary.words([], ["Extra"]) == "Extra")
    }

    @Test func olderReadingHasDaysWithoutTimes() {
        let summary = ReadingSummary([], record: finished(4...6), began: noon.addingTimeInterval(86_400))
        #expect(summary.total == 0 && summary.average == nil)
        #expect(summary.days.map(\.chapters) == ["Chapters 4 to 6"] && summary.days[0].seconds == 0)
        // After the log began, only real sittings make a line.
        #expect(ReadingSummary([], record: finished(4...6), began: .distantPast).days.isEmpty)
    }

    @Test func anotherCopyOfAChapterIsTheSameChapter() {
        var record = SeriesRecord()
        record.chapters = [Chapter(id: "a", seriesID: "s", number: "1", groups: ["A"]), Chapter(id: "b", seriesID: "s", number: "1", groups: ["B"])]
        record.marks = ["a": ReadMark(finished: true, updatedAt: noon)]
        let summary = ReadingSummary([ReadSession(chapter: "a", start: noon, seconds: 100)], record: record, began: .distantPast)
        #expect(summary.seconds(record.chapters[1]) == 100 && record.readable.count == 1)
    }

    @Test func timesReadLikeTheDesign() {
        #expect([20.0, 2700, 4800, 7200, 141_180].map(\.spent) == ["1 min", "45 min", "1h 20m", "2h", "39h 13m"])
        #expect(354.0.perChapter == "5.9 min" && 360.0.perChapter == "6 min")
        #expect(5000.0.estimate == "About 1h 23m" && 88_000.0.estimate == "About 24h")
    }
}

@MainActor struct ReadingLogTests {
    @Test func sittingsAreKeptAndShortOnesAreNot() async throws {
        let place = folder(), library = await open(place), series = DemoSource.series(0), key = series.key
        await library.add(series)
        var first = session(1, 12, at: .now)
        await library.keep(first, series: series, done: false)
        first.seconds = 95
        await library.keep(first, series: series, done: false)
        // Closed suddenly here: what was saved is still there.
        #expect(await open(place).log(for: key).map(\.seconds) == [95])
        await library.keep(first, series: series, done: true)
        await library.keep(session(1, 60, at: .now), series: series, done: true)
        await library.keep(session(2, 29, at: .now), series: series, done: true)
        let again = await open(place)
        #expect(await again.log(for: key).map(\.seconds) == [95, 60])
        #expect(again.entry(key)?.seconds == 155)
    }

    @Test func bringingInAndroidTimesTwiceAddsNothing() async throws {
        let library = await open(folder()), series = DemoSource.series(0), key = series.key
        await library.add(series)
        try await library.refresh(series)
        #expect(await library.mark(ReadMark(page: 4, pageCount: 12, updatedAt: noon.addingTimeInterval(-9)), chapter: DemoSource.chapters(0)[600], series: series))
        await library.keep(session(1, 100, at: .now), series: series, done: true)
        let android: [ReadSession] = [.fromAndroid("s0-c1", number: "1", title: nil, start: noon, seconds: 240), .fromAndroid("s0-c2", number: "2", title: nil, start: noon, seconds: 60)]
        let progress = library.records[key]?.marks
        #expect(await library.bring(android, lastVisit: (DemoSource.chapters(0)[0], noon), rating: 4, to: key))
        #expect(await library.bring(android, lastVisit: (DemoSource.chapters(0)[0], noon), rating: 2, to: key) == false)
        #expect(library.logs[key]?.map(\.seconds).sorted() == [60, 100, 240])
        // The larger total wins, and a smaller one never takes time away.
        #expect(await library.bring([.fromAndroid("s0-c2", number: "2", title: nil, start: noon, seconds: 90)], lastVisit: nil, to: key))
        #expect(await library.bring([.fromAndroid("s0-c2", number: "2", title: nil, start: noon, seconds: 10)], lastVisit: nil, to: key) == false)
        #expect(library.entry(key)?.seconds == 430 && library.rating(key) == 4)
        #expect(library.records[key]?.marks == progress && library.history.first?.readAt == noon)
        // Nothing is made up for a series that isn't here.
        #expect(await library.bring(android, lastVisit: nil, to: DemoSource.series(5).key) == false)
        #expect(library.entries.count == 1)
    }

    @Test func clearingHistoryKeepsTimesAndProgress() async throws {
        let place = folder(), library = await open(place), series = DemoSource.series(0), key = series.key
        await library.add(series)
        #expect(await library.mark(ReadMark(page: 4, pageCount: 12, updatedAt: .now), chapter: DemoSource.chapters(0)[3], series: series))
        await library.keep(session(1, 100, at: .now), series: series, done: true)
        await library.clearHistory()
        let again = await open(place)
        #expect(again.history.isEmpty && again.entries.count == 1)
        #expect(await again.record(for: series).marks.count == 1)
        #expect(await again.log(for: key).count == 1)
    }

    @Test func anOlderLibraryOpensWithEverythingItHad() async throws {
        let place = folder(), before = await open(place)
        for index in 0..<3 {
            let series = DemoSource.series(index)
            await before.add(series)
            try await before.refresh(series)
            #expect(await before.mark(ReadMark(page: 2, pageCount: 12, finished: true, updatedAt: noon.addingTimeInterval(Double(index))), chapter: DemoSource.chapters(index)[4], series: series))
        }
        await before.setCategory("Later", true, key: DemoSource.series(1).key)
        // Take away what older versions never wrote, and leave their shorter history.
        let files = FileManager.default
        for name in ["reading.json", "ratings.json", "categories.json", "log"] { try? files.removeItem(at: place.appending(path: name)) }
        let old = try JSONEncoder().encode(Array(before.history.prefix(1)))
        let text = String(decoding: old, as: UTF8.self)
        #expect(!text.contains("spent"))
        try old.write(to: place.appending(path: "history.json"))

        let after = await open(place)
        #expect(after.warning == nil && after.entries.map(\.id) == before.entries.map(\.id))
        #expect(after.entries.map(\.read) == [1, 1, 1] && after.entries[1].categories == ["Favorites", "Later"])
        // Series the shorter list had dropped are back, newest first, with a day but no time.
        #expect(after.history.map(\.series.id) == ["s2", "s1", "s0"])
        await after.prepare(DemoSource.series(0))
        #expect(after.summary(DemoSource.series(0).key).days.map(\.seconds) == [0])
    }

    @Test func backupsCarryTheLogAndStarsAndOldOnesStillOpen() async throws {
        let first = await open(folder()), second = await open(folder()), series = DemoSource.series(0), other = DemoSource.series(1), file = folder()
        await first.add(series)
        await first.keep(session(1, 100, at: .now), series: series, done: true)
        // Read, but not in the library.
        #expect(await first.mark(ReadMark(page: 1, pageCount: 12, updatedAt: .now), chapter: DemoSource.chapters(1)[0], series: other))
        await first.keep(session(1, 70, at: .now, series: 1), series: other, done: true)
        await first.rate(5, series.key)
        let data = try await first.makeBackup().data()
        try data.write(to: file)
        for _ in 0..<2 { #expect(await second.restore(try await LibraryBackup.read(file))) }
        #expect(second.logs[series.key]?.map(\.seconds) == [100] && second.logs[other.key]?.map(\.seconds) == [70])
        #expect(second.rating(series.key) == 5 && second.entry(series.key)?.seconds == 100)

        var old = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for key in ["logs", "ratings", "categories"] { old[key] = nil }
        try JSONSerialization.data(withJSONObject: old).write(to: file)
        let third = await open(folder())
        #expect(await third.restore(try await LibraryBackup.read(file)))
        #expect(third.entries.count == 1 && third.logs[series.key]?.isEmpty != false)
    }

    @Test func onlyReadingTimesCanBeBroughtIn() async throws {
        let id = "11111111-2222-3333-4444-555555555555", chapterID = "aaaaaaaa-2222-3333-4444-555555555555"
        var title = WireWriter(), chapter = WireWriter(), visit = WireWriter(), all = WireWriter(), source = WireWriter()
        title.number(1, AndroidMangaDex.source); title.text(2, "/manga/\(id)"); title.text(3, "Lanterns"); title.number(100, 0); title.number(1102, 3)
        chapter.text(1, "/chapter/\(chapterID)"); chapter.text(2, "Ch.7"); chapter.number(4, 1); chapter.float(9, 7)
        visit.text(1, "/chapter/\(chapterID)"); visit.number(2, 1_760_000_000_000); visit.number(3, 240_000)
        title.data(16, chapter.bytes); title.data(104, visit.bytes)
        all.data(1, title.bytes)
        source.text(1, "MangaDex"); source.number(2, AndroidMangaDex.source)
        all.data(101, source.bytes)
        let file = folder()
        try Data(all.bytes).write(to: file)
        let library = await open(folder()), series = Series(id: id, sourceID: "mangadex", title: "Lanterns"), restore = BackupRestore()
        await library.add(series)
        await restore.open(file)
        for expected in [1, 0] {
            await restore.bringReadingOnly(into: library)
            #expect(restore.broughtCount == expected)
        }
        #expect(library.logs[series.key]?.map(\.seconds) == [240] && library.logs[series.key]?.first?.number == "7")
        #expect(library.rating(series.key) == 3 && library.history.first?.readAt == noon)
        #expect(library.records[series.key]?.marks.isEmpty == true)
        #expect(library.summary(series.key).days.map(\.chapters) == ["Chapter 7"])
    }

    @Test func threeHundredSeriesAllStay() async throws {
        let place = folder(), library = await open(place)
        var items: [HistoryItem] = []
        for index in 0..<350 {
            let series = Series(id: "x\(index)", sourceID: "demo", title: "Series \(index)")
            items.append(HistoryItem(series: series, chapter: Chapter(id: "c\(index)", seriesID: series.id, number: "1"), mark: ReadMark(page: 1, updatedAt: noon.addingTimeInterval(-Double(index)))))
        }
        #expect(await library.restore(LibraryBackup(items: [], news: [], history: items)))
        #expect(await library.mark(ReadMark(page: 1, pageCount: 12, updatedAt: .now), chapter: DemoSource.chapters(0)[0], series: DemoSource.series(0)))
        #expect(await open(place).history.count == 351)
    }
}

/// The reader itself, with its clock.
@MainActor @Suite(.serialized) struct ReaderClockTests {
    private func reader() async throws -> (ReaderModel, LibraryStore) {
        let library = await open(folder()), series = DemoSource.series(0)
        let model = ReaderModel(series: series, chapter: DemoSource.chapters(0)[5], library: library, downloads: DownloadStore(folder: folder(), sources: library.sources), savesNext: false)
        model.load()
        for _ in 0..<100 where model.pages.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        return (model, library)
    }

    @Test func nothingCountsWhileTheAppIsAway() async throws {
        let (model, library) = try await reader()
        #expect(model.isCounting)
        model.pauseClock()
        #expect(!model.isCounting)
        let sitting = model.sitting
        model.resumeClock()
        #expect(model.isCounting && model.sitting == sitting)
        // Away longer than five minutes, so it's a new sitting.
        model.pauseClock()
        model.resumeClock(.now.addingTimeInterval(400))
        #expect(model.isCounting && model.sitting != sitting)
        model.close()
        #expect(!model.isCounting && model.sitting == nil)
        try await Task.sleep(for: .milliseconds(200))
        // Only a moment each, so nothing goes in the log.
        #expect(await library.log(for: model.series.key).isEmpty)
    }

    @Test func eachChapterHasItsOwnSitting() async throws {
        let (model, _) = try await reader()
        let first = model.sitting
        model.flow(to: DemoSource.chapters(0)[4], pages: model.pages, place: PagePlace())
        #expect(model.isCounting && model.sitting != nil && model.sitting != first)
        model.close()
    }
}

/// Folding relies on scroll offsets being counted from the top of the content, below any bar.
@MainActor struct ScrollOffsetTests {
    private struct Bench: View {
        var track: ScrollTrack
        @State private var position = ScrollPosition()
        var body: some View {
            ScrollView { Color.red.frame(height: 4000) }
                .tracksScroll(track, $position)
                .safeAreaInset(edge: .top, spacing: 0) { Color.blue.frame(height: 72) }
                .task { track.move($position, to: 500) }
        }
    }

    @Test func scrollingToAnOffsetLandsThere() async throws {
        // SwiftUI only draws in a window that belongs to a scene.
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let track = ScrollTrack(), window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 466, height: 678)
        window.rootViewController = UIHostingController(rootView: Bench(track: track))
        window.isHidden = false
        try await Task.sleep(for: .milliseconds(900))
        if abs(track.offset - 500) >= 1 { Issue.record("landed at \(track.offset)") }
        window.isHidden = true
    }
}
