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
    /// Goes to the end, and waits for the next chapter to join on if there is one.
    private func goToEnd(_ controller: PagesController, _ model: ReaderModel, _ mode: ReadingMode = .scroll) async {
        model.goToEnd()
        for _ in 0..<40 {
            await update(controller, model, mode)
            if controller.parts.count > 1 { return }
        }
    }
    private func move(_ controller: PagesController, to item: Int, _ mode: ReadingMode) {
        let frame = controller.layout.frames[item]
        controller.isGuided = true
        if mode == .pages { controller.collection.contentOffset.x = frame.minX } else { controller.collection.contentOffset.y = frame.minY + 10 }
        controller.isGuided = false
        controller.landed()
    }

    @Test(arguments: [ReadingMode.scroll, .pages]) func theNextChapterJoinsOnAndYouScrollIntoIt(mode: ReadingMode) async throws {
        let (model, controller, window, library) = try await open(1, mode)
        let first = model.chapter, next = DemoSource.chapters(0)[0], generation = model.generation
        #expect(controller.parts.count == 1)
        await goToEnd(controller, model, mode)
        #expect(controller.parts.map(\.chapter.id) == [first.id, next.id])
        #expect(controller.cardState(0) == .ready("Chapter 639") && controller.cardState(1) == .caughtUp)
        // Joining moves nothing, and you're still in the first chapter.
        #expect(model.chapter.id == first.id && controller.place.page == 11)

        move(controller, to: controller.parts[1].start, mode)
        #expect(model.chapter.id == next.id && model.page == 0 && model.pages.count == 12)
        await update(controller, model, mode)
        #expect(model.generation == generation && controller.place.page == controller.parts[1].start)
        for _ in 0..<50 where library.records[model.series.key]?.marks[first.id]?.finished != true { try await Task.sleep(for: .milliseconds(20)) }
        #expect(library.records[model.series.key]?.marks[first.id]?.finished == true)

        // And back up again.
        move(controller, to: 5, mode)
        #expect(model.chapter.id == first.id && model.page == 5)
        // The Next button goes to the one that's already there.
        model.open(next)
        await update(controller, model, mode)
        #expect(model.chapter.id == next.id && model.generation == generation && controller.place == PagePlace(page: controller.parts[1].start))
        window.isHidden = true
    }

    @Test(arguments: [ReadingMode.scroll, .pages]) func withEndPagesOffChaptersRunStraightOn(mode: ReadingMode) async throws {
        let (model, controller, window, _) = try await open(1, mode)
        await goToEnd(controller, model, mode)
        let start = controller.parts[1].start
        #expect(controller.layout.frames[start - 1].height > 0)
        controller.apply(pages: model.pages, generation: model.generation, margin: 0, mode: mode, jump: model.jump, endPage: false)
        controller.view.layoutIfNeeded()
        let frames = controller.layout.frames
        #expect(frames[start - 1].height == 0)
        #expect(mode == .pages ? abs(frames[start].minX - frames[start - 2].minX) == frames[start].width : frames[start].minY == frames[start - 2].maxY)
        // The very last one stays, to say there's no more.
        #expect(frames[controller.parts[1].end].height > 0)
        #expect(controller.place.page == 11)
        window.isHidden = true
    }

    @Test func theNewestChapterHasNothingAfterIt() async throws {
        let (model, controller, window, _) = try await open(0)
        model.goToEnd()
        for _ in 0..<5 { await update(controller, model) }
        #expect(controller.parts.count == 1 && controller.cardState(0) == .caughtUp)
        #expect(model.chapter.id == DemoSource.chapters(0)[0].id)
        window.isHidden = true
    }

    @Test func pinchingInAddsMarginsAndPinchingOutUsesThemUpBeforeZooming() async throws {
        let (model, controller, window, _) = try await open(3)
        model.scrub(to: 5)
        await update(controller, model)
        var kept: [Double] = []
        controller.marginChanged = { kept.append($0) }
        let point = CGPoint(x: 233, y: 250)
        func pinch(_ scales: CGFloat...) {
            controller.beginPinch(at: point)
            scales.forEach { controller.changePinch(by: $0, at: point) }
            controller.endPinch(at: point)
        }
        let spot = try #require(controller.spot(at: point))
        pinch(0.95, 0.8)
        #expect(controller.layout.margin == 47 && controller.layout.zoom == 1 && kept == [47])
        let after = try #require(controller.spot(at: point))
        #expect(after.page == spot.page && abs(after.y - spot.y) < 0.01)
        // Never narrower than the limit.
        pinch(0.2)
        #expect(controller.layout.margin == 140 && kept.last == 140)
        // Out to the edges takes the margins away again.
        pinch(1.5, 466.0 / 186)
        #expect(controller.layout.margin == 0 && controller.layout.zoom == 1 && kept.last == 0)
        // A close look keeps the margins you had.
        pinch(0.8)
        let count = kept.count
        pinch(1.2, 3)
        #expect(controller.layout.zoom > 2.9 && controller.layout.margin == 47 && kept.count == count)
        pinch(0.1)
        #expect(controller.layout.zoom == 1 && controller.layout.margin == 47 && kept.count == count)
        window.isHidden = true
    }

    @Test func savingWaitsForTheScrollingToStop() async throws {
        let (model, _, window, library) = try await open(3)
        func saved() -> Int? { library.records[model.series.key]?.marks[model.chapter.id]?.page }
        model.isScrolling = true
        model.moved(to: PagePlace(page: 4, fraction: 0.5), atEnd: false)
        try await Task.sleep(for: .seconds(3))
        #expect(saved() != 4)
        model.isScrolling = false
        for _ in 0..<30 where saved() != 4 { try await Task.sleep(for: .milliseconds(100)) }
        #expect(saved() == 4)
        // Leaving doesn't wait for anything.
        model.isScrolling = true
        model.moved(to: PagePlace(page: 6, fraction: 0), atEnd: false)
        _ = await model.finishSaving()?.value
        #expect(saved() == 6)
        window.isHidden = true
    }

    @Test func aTallPictureIsCutIntoPiecesThatMeet() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func image(_ height: CGFloat) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 80, height: height), format: format).image { $0.fill(CGRect(x: 0, y: 0, width: 80, height: height)) }
        }
        #expect(Picture(image(3000)).pieces.count == 1)
        let tall = Picture(image(9001))
        #expect(tall.pieces.count == 5 && tall.size == CGSize(width: 80, height: 9001))
        #expect(tall.pieces.map(\.size.height).reduce(0, +) == 9001)
        let view = PictureView(frame: CGRect(x: 0, y: 0, width: 466, height: 52431))
        view.show(tall)
        #expect(view.pieces.count == 5)
        for (above, below) in zip(view.pieces, view.pieces.dropFirst()) { #expect(abs(above.frame.maxY - below.frame.minY) < 0.001) }
        #expect(abs((view.pieces.last?.frame.maxY ?? 0) - 52431) < 1)
    }

    @Test func fullSpeedIsOnlyAskedForWhileScrolling() {
        let one = NSObject(), two = NSObject(), smooth = SmoothScrolling()
        smooth.hold(one, true)
        smooth.hold(two, true)
        smooth.hold(one, false)
        #expect(smooth.isOn)
        smooth.hold(two, false)
        #expect(!smooth.isOn)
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
