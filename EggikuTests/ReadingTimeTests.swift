import EggikuBackup
import EggikuSourceAPI
import Foundation
import Testing
@testable import Eggiku

@MainActor struct ReadingTimeTests {
    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }
    private func open(_ folder: URL) async -> LibraryStore {
        let library = LibraryStore(folder: folder, sources: SourceRegistry(all: [DemoSource()]))
        await library.load()
        return library
    }

    @Test func theClockStopsWhenNothingMoves() {
        let start = Date(timeIntervalSince1970: 1_000_000)
        var clock = ReadClock()
        #expect(clock.stop(start) == 0)
        clock.start(start)
        clock.ping(start.addingTimeInterval(20))
        // Left alone for ten minutes: only the first 30 seconds of it count.
        clock.ping(start.addingTimeInterval(620))
        #expect(clock.stop(start.addingTimeInterval(630)) == 60)
        #expect(clock.stop(start.addingTimeInterval(700)) == 0)
    }

    @Test func timeAddsUpAndIsKept() async throws {
        let place = folder(), library = await open(place), series = DemoSource.series(0)
        await library.add(series)
        try await library.refresh(series)
        for chapter in DemoSource.chapters(0).suffix(5) {
            await library.addTime(60, chapter: chapter, series: series)
            await library.addTime(60, chapter: chapter, series: series)
            #expect(await library.mark(ReadMark(page: 11, pageCount: 12, finished: true, updatedAt: .now), chapter: chapter, series: series))
        }
        // Reading it again isn't another chapter.
        #expect(await library.mark(ReadMark(page: 3, pageCount: 12, updatedAt: .now), chapter: DemoSource.chapters(0).last!, series: series))
        let again = await open(place), entry = try #require(again.entry(series.key))
        #expect(entry.seconds == 600 && entry.pace == 120)
        #expect(again.readingTime(days: 1) == 600 && again.chaptersRead(days: 1) == 5 && again.streak() == 1)
        #expect(again.catchUp(entry) == Double(entry.left) * 120)
        #expect(again.secondsPerChapter() == 120)
    }

    @Test func beforeAnyReadingThePaceIsAGuessAndThereIsNoDate() async throws {
        let library = await open(folder()), series = DemoSource.series(1)
        await library.add(series)
        try await library.refresh(series)
        let entry = try #require(library.entry(series.key))
        #expect(library.catchUp(entry) == Double(entry.left) * 300)
        #expect(library.doneBy(library.catchUp(entry)) == nil && library.streak() == 0)
    }

    @Test func timesFromAnotherPhoneAreNotCountedTwice() async throws {
        let library = await open(folder()), series = DemoSource.series(0), chapter = DemoSource.chapters(0)[0]
        await library.add(series)
        await library.addTime(100, chapter: chapter, series: series)
        await library.takeTimes([chapter.id: 40], key: series.key)
        #expect(library.records[series.key]?.times == [chapter.id: 100])
        await library.takeTimes([chapter.id: 150, "other": 30], key: series.key)
        #expect(library.records[series.key]?.times == [chapter.id: 150, "other": 30])
        #expect(library.entry(series.key)?.seconds == 180)
    }

    @Test func aBackupKeepsReadingTime() async throws {
        let first = await open(folder()), second = await open(folder()), series = DemoSource.series(0), file = folder()
        await first.add(series)
        await first.addTime(90, chapter: DemoSource.chapters(0)[0], series: series)
        try await first.makeBackup().data().write(to: file)
        for _ in 0..<2 { #expect(await second.restore(try await LibraryBackup.read(file))) }
        #expect(second.entry(series.key)?.seconds == 90 && second.readingTime(days: 1) == 90)
    }

    @Test func androidHistoryAndTimesArrive() async throws {
        let id = "11111111-2222-3333-4444-555555555555", early = "aaaaaaaa-2222-3333-4444-555555555555", late = "bbbbbbbb-2222-3333-4444-555555555555"
        let day = Date(timeIntervalSince1970: 1_760_000_000)
        var title = WireWriter(), all = WireWriter(), source = WireWriter()
        title.number(1, AndroidMangaDex.source); title.text(2, "/manga/\(id)"); title.text(3, "Lanterns")
        for (chapterID, isRead) in [(early, true), (late, false)] {
            var chapter = WireWriter(), visit = WireWriter()
            chapter.text(1, "/chapter/\(chapterID)"); chapter.text(2, "Ch."); if isRead { chapter.number(4, 1) }
            visit.text(1, "/chapter/\(chapterID)"); visit.number(2, isRead ? 1_760_000_000_000 : 1_760_000_060_000); if isRead { visit.number(3, 240_000) }
            title.data(16, chapter.bytes); title.data(104, visit.bytes)
        }
        all.data(1, title.bytes)
        source.text(1, "MangaDex"); source.number(2, AndroidMangaDex.source)
        all.data(101, source.bytes)
        let backup = try AndroidBackup(data: Data(all.bytes))
        let choice = try #require(BackupChoices(backup).titles.first)
        let series = Series(id: id, sourceID: "mangadex", title: "Lanterns")
        let library = await open(folder())
        _ = await library.restore([BackupRestore.arrival(choice, series: series)])
        // Opened last but not read any further, so it shows in History without being marked read.
        let visit = try #require(library.history.first)
        #expect(library.history.count == 1 && visit.chapter.id == late && !visit.finished && visit.readAt == day.addingTimeInterval(60))
        #expect(library.records[series.key]?.marks.keys.map { $0 } == [early])
        #expect(library.records[series.key]?.times == [early: 240])
    }

    @Test func timesReadNaturally() {
        #expect([30.0, 60, 2700, 7200, 12_000, 37_800, 41_400].map(\.readingTime) == ["Under a minute", "1 min", "45 min", "2 h", "3 h 20 min", "11 h", "12 h"])
    }
}
