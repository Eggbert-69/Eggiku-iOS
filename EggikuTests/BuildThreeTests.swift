import EggikuSourceAPI
import Foundation
import Testing
import UIKit
@testable import Eggiku

private func temporary() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }
private func empty(_ folder: URL = temporary()) -> LibraryStore { LibraryStore(folder: folder, sources: SourceRegistry(all: [DemoSource()])) }

@MainActor struct BackupFileTests {
    private func filled(_ folder: URL = temporary()) async throws -> LibraryStore {
        let library = empty(folder)
        for index in 0..<3 {
            let series = DemoSource.series(index)
            await library.add(series)
            try await library.refresh(series)
        }
        await library.setRead(true, Array(DemoSource.chapters(0).suffix(5)), series: DemoSource.series(0))
        _ = await library.mark(ReadMark(page: 4, offset: 0.3, pageCount: 12, updatedAt: .now), chapter: DemoSource.chapters(1)[2], series: DemoSource.series(1))
        await library.setCategory("Later", true, key: DemoSource.series(2).key)
        return library
    }

    @Test func aBackupRebuildsTheWholeLibraryOnAnotherCopy() async throws {
        let first = try await filled()
        let file = temporary()
        try await first.makeBackup().data().write(to: file)
        let folder = temporary(), second = empty(folder)
        let backup = try await LibraryBackup.read(file)
        #expect(await second.restore(backup))
        // Read back from disk, the way the next launch would.
        let reopened = empty(folder)
        await reopened.load()
        #expect(reopened.entries.map(\.id) == first.entries.map(\.id))
        #expect(reopened.entries.map(\.categories) == first.entries.map(\.categories))
        #expect(reopened.entries.map(\.nextLabel) == first.entries.map(\.nextLabel))
        for entry in first.entries {
            let record = await reopened.record(for: entry.series)
            #expect(record.marks == first.records[entry.id]?.marks)
            #expect(record.chapters == first.records[entry.id]?.chapters)
        }
    }

    @Test func restoringKeepsNewerProgressAndRemovesNothing() async throws {
        let library = try await filled()
        let backup = try await library.makeBackup()
        let series = DemoSource.series(1), chapter = DemoSource.chapters(1)[2]
        _ = await library.mark(ReadMark(page: 9, pageCount: 12, updatedAt: .now.addingTimeInterval(5)), chapter: chapter, series: series)
        await library.add(DemoSource.series(7))
        #expect(await library.restore(backup))
        #expect(library.records[series.key]?.marks[chapter.id]?.page == 9)
        #expect(library.contains(DemoSource.series(7).key))
        #expect(library.entries.count == 4)
    }

    @Test func damagedProgressStopsTheBackup() async throws {
        let folder = temporary()
        _ = try await filled(folder)
        try Data("{".utf8).write(to: folder.appending(path: "series/\(DemoSource.series(2).key.fileName).json"))
        await #expect(throws: LibraryBackup.Failure.damagedLibrary) { _ = try await empty(folder).makeBackup() }
    }

    @Test func otherFilesAreRefused() async throws {
        #expect(throws: LibraryBackup.Failure.notABackup) { _ = try LibraryBackup(data: Data("[]".utf8)) }
        #expect(throws: LibraryBackup.Failure.tooNew) { _ = try LibraryBackup(data: Data(#"{"kind":"eggiku-iphone-library","version":99}"#.utf8)) }
    }
}

@MainActor @Suite(.serialized) struct ReaderEndTests {
    /// The real reader at the Duo's folded size, in the chapter before the newest.
    private func open(_ index: Int, _ mode: ReadingMode = .scroll) async throws -> (ReaderModel, PagesController, UIWindow, LibraryStore) {
        let library = empty()
        let series = DemoSource.series(0)
        try await library.refresh(series)
        let model = ReaderModel(series: series, chapter: DemoSource.chapters(0)[index], library: library, downloads: DownloadStore(folder: temporary(), sources: library.sources), savesNext: false)
        let controller = PagesController(model: model)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = controller
        window.isHidden = false
        model.load()
        for _ in 0..<100 where model.pages.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        await update(controller, model, mode)
        return (model, controller, window, library)
    }
    private func update(_ controller: PagesController, _ model: ReaderModel, _ mode: ReadingMode = .scroll) async {
        controller.apply(pages: model.pages, generation: model.generation, margin: 0, mode: mode, jump: model.jump)
        controller.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(60))
        controller.view.layoutIfNeeded()
    }
    private func goToEnd(_ controller: PagesController, _ model: ReaderModel, _ mode: ReadingMode = .scroll) async {
        model.goToEnd()
        // The last page has to load before the end counts.
        for _ in 0..<40 {
            await update(controller, model, mode)
            if !controller.nextButton.isHidden { return }
        }
    }

    @Test(arguments: [ReadingMode.scroll, .pages]) func theEndLeadsToTheNextChapter(mode: ReadingMode) async throws {
        let (model, controller, window, library) = try await open(1, mode)
        #expect(controller.nextButton.isHidden)
        await goToEnd(controller, model, mode)
        #expect(!controller.nextButton.isHidden)
        #expect(controller.nextButton.configuration?.title == "Next: Chapter 639")
        let finished = model.chapter
        controller.openNext()
        #expect(model.chapter.id == DemoSource.chapters(0)[0].id)
        for _ in 0..<100 where model.pages.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        await update(controller, model, mode)
        #expect(controller.place == PagePlace())
        #expect(controller.nextButton.isHidden)
        for _ in 0..<50 where library.records[model.series.key]?.marks[finished.id] == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(library.records[model.series.key]?.marks[finished.id]?.finished == true)
        window.isHidden = true
    }

    @Test func theNewestChapterHasNothingAfterIt() async throws {
        let (model, controller, window, _) = try await open(0)
        await goToEnd(controller, model)
        #expect(!controller.nextButton.isHidden)
        #expect(!controller.nextButton.isEnabled)
        controller.openNext()
        #expect(model.chapter.id == DemoSource.chapters(0)[0].id)
        window.isHidden = true
    }

    @Test func zoomingKeepsTheSpotUnderYourFingersAndYourPlace() async throws {
        let (model, controller, window, _) = try await open(3)
        model.scrub(to: 5)
        await update(controller, model)
        let point = CGPoint(x: 300, y: 250)
        let spot = try #require(controller.spot(at: point))
        controller.setZoom(2.5, keeping: spot, under: point)
        let after = try #require(controller.spot(at: point))
        #expect(after.page == spot.page)
        #expect(abs(after.x - spot.x) < 0.01 && abs(after.y - spot.y) < 0.01)
        // Pages arriving and folding leave you where you were.
        let place = controller.place, across = controller.collection.contentOffset.x
        #expect(across > 0)
        controller.gotRatio(2.2, at: 1, generation: model.generation)
        await update(controller, model)
        #expect(controller.place == place)
        #expect(controller.collection.contentOffset.x == across)
        // All the way out again fits the screen exactly.
        controller.setZoom(0.4, keeping: after, under: point)
        #expect(controller.layout.zoom == 1)
        #expect(controller.collection.contentOffset.x == 0)
        #expect(controller.layout.collectionViewContentSize.width == 466)
        window.isHidden = true
    }
}

@MainActor struct AlertTests {
    private func new(_ index: Int, _ chapter: Int = 0) -> NewChapter { NewChapter(series: DemoSource.series(index), chapter: DemoSource.chapters(index)[chapter], foundAt: .now) }

    @Test func manyChaptersMakeOneAlert() {
        #expect(ChapterAlerts.words(for: []) == nil)
        #expect(ChapterAlerts.words(for: [new(7)])?.body == "Chapter 235 is out")
        #expect(ChapterAlerts.words(for: [new(7), new(7, 1)])?.body == "2 new chapters")
        let many = ChapterAlerts.words(for: (0..<5).map { new($0) })
        #expect(many?.title == "5 new chapters")
        #expect(many?.body == "Paper Lanterns, Northbound, The Clockmaker's Apprentice and 2 more")
    }

    @Test func aBackgroundCheckTakesTurnsAndReportsOnlyWhatIsNew() async throws {
        let folder = temporary(), defaults = UserDefaults(suiteName: UUID().uuidString)!
        let library = empty(folder)
        for index in [1, 7] { await library.add(DemoSource.series(index)) }
        #expect(await library.checkInBackground(defaults, seconds: -1).isEmpty)
        #expect(library.records[DemoSource.series(1).key]?.chapters.isEmpty == true)
        // The first look at a series isn't news.
        #expect(await library.checkInBackground(defaults).isEmpty)
        #expect(library.records[DemoSource.series(7).key]?.chapters.count == 235)
        #expect((defaults.dictionary(forKey: "library.checkedEach") ?? [:]).count == 2)
    }

    @Test func descriptionsKeepOnlyTheirWords() {
        #expect(AboutScreen.plain("**Bold** and [a link](https://example.com)") == "Bold and a link")
        #expect(AboutScreen.plain("  ") == nil)
    }
}

@MainActor struct HistoryTests {
    private func read(_ library: LibraryStore, _ index: Int, chapter: Int, page: Int = 3, finished: Bool = false, ago: Double = 0) async {
        _ = await library.mark(ReadMark(page: page, pageCount: 12, finished: finished, updatedAt: .now.addingTimeInterval(-ago)), chapter: DemoSource.chapters(index)[chapter], series: DemoSource.series(index))
    }

    @Test func readingIsRememberedEvenOutsideTheLibrary() async throws {
        let folder = temporary(), library = empty(folder)
        try await library.refresh(DemoSource.series(1))
        await read(library, 0, chapter: 4, ago: 60)
        await read(library, 1, chapter: 2, finished: true, ago: 30)
        await read(library, 0, chapter: 3, page: 7)
        #expect(library.entries.isEmpty)
        #expect(library.history.map(\.series.id) == ["s0", "s1"])
        #expect(library.history[0].page == 7)
        #expect(library.continuing(library.history[0])?.id == DemoSource.chapters(0)[3].id)
        #expect(library.continuing(library.history[1])?.id == DemoSource.chapters(1)[1].id)
        let reopened = empty(folder)
        await reopened.load()
        #expect(reopened.history == library.history)
    }

    @Test func clearingKeepsProgressAndStaysCleared() async throws {
        let folder = temporary(), library = empty(folder)
        let series = DemoSource.series(0)
        await library.add(series)
        try await library.refresh(series)
        await read(library, 0, chapter: 4)
        await read(library, 1, chapter: 4)
        await library.forget(DemoSource.series(1).key)
        #expect(library.history.map(\.series.id) == ["s0"])
        await library.clearHistory()
        let reopened = empty(folder)
        await reopened.load()
        #expect(reopened.history.isEmpty)
        #expect(reopened.records[series.key]?.marks[DemoSource.chapters(0)[4].id]?.page == 3)
    }

    @Test func anOlderLibraryStartsWithItsOwnHistory() async throws {
        let folder = temporary(), library = empty(folder)
        let series = DemoSource.series(0)
        await library.add(series)
        try await library.refresh(series)
        await read(library, 0, chapter: 4)
        // Versions before this one had no history file.
        try FileManager.default.removeItem(at: folder.appending(path: "history.json"))
        let updated = empty(folder)
        await updated.load()
        #expect(updated.history.map(\.chapter.id) == [DemoSource.chapters(0)[4].id])
        #expect(updated.history.first?.page == 3)
    }

    @Test func aBackupCarriesHistory() async throws {
        let first = empty(), second = empty()
        await read(first, 0, chapter: 4)
        await read(second, 1, chapter: 4, ago: 90)
        let data = try await first.makeBackup().data()
        let backup = try LibraryBackup(data: data)
        #expect(await second.restore(backup))
        #expect(second.history.map(\.series.id) == ["s0", "s1"])
    }
}

/// Fails the first time, the way a busy site does right after a restore.
private actor Flaky { var calls = 0; func next() -> Int { calls += 1; return calls } }
private nonisolated struct FlakySource: ComicSource {
    let id = "demo", name = "Flaky", count = Flaky()
    func search(_ query: SearchQuery, page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func latest(page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func popular(page: Int) async throws -> ResultPage<Series> { ResultPage(items: [], hasMore: false) }
    func series(id: String) async throws -> Series { throw SourceError.notFound }
    func chapters(seriesID: String) async throws -> [Chapter] {
        if await count.next() == 1 { throw SourceError.offline }
        return [Chapter(id: "\(seriesID)-c1", seriesID: seriesID, number: "1", pageCount: 5)]
    }
    func pages(chapterID: String) async throws -> PageSet { throw SourceError.noPages }
    func reportImage(_ report: ImageReport) async {}
}

@MainActor struct MissingChapterTests {
    @Test func restoredSeriesGetTheirChaptersLater() async {
        let source = FlakySource()
        let library = LibraryStore(folder: temporary(), sources: SourceRegistry(all: [source]))
        for index in 0..<3 { await library.add(DemoSource.series(index)) }
        // Offline stops early and forgets nothing.
        await library.fetchMissing()
        #expect(library.entries.allSatisfy { $0.total == 0 })
        await library.fetchMissing()
        #expect(library.entries.allSatisfy { $0.nextLabel == "Chapter 1" })
        #expect(await source.count.calls == 4)
        // Nothing is missing now, so nothing is asked for.
        await library.fetchMissing()
        #expect(await source.count.calls == 4)
    }
}

@MainActor struct ReaderTapTests {
    @Test func aTapClosesTheOptionsBeforeAnythingElse() {
        let library = empty()
        let model = ReaderModel(series: DemoSource.series(0), chapter: DemoSource.chapters(0)[0], library: library, downloads: DownloadStore(folder: temporary(), sources: library.sources), savesNext: false)
        model.showsOptions = true
        model.toggleControls()
        #expect(!model.showsOptions && model.showsControls)
        model.toggleControls()
        #expect(!model.showsControls)
    }
}
