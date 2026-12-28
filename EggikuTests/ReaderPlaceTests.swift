import EggikuSourceAPI
import Foundation
import Testing
import UIKit
@testable import Eggiku

private func makeStores() -> (LibraryStore, DownloadStore) {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let sources = SourceRegistry(all: [DemoSource()])
    return (LibraryStore(folder: folder.appending(path: "library"), sources: sources), DownloadStore(folder: folder.appending(path: "downloads"), sources: sources))
}

/// Drives the real reader at the Duo's two sizes.
@MainActor private final class Bench {
    static let folded = CGSize(width: 466, height: 678)
    static let unfolded = CGSize(width: 669, height: 951)
    let model: ReaderModel
    var controller: PagesController
    let window = UIWindow(frame: CGRect(origin: .zero, size: Bench.unfolded))
    var mode = ReadingMode.scroll
    var margin: CGFloat = 0

    init(layout: ReadingLayout = .strip) async throws {
        var series = DemoSource.series(0)
        series.layout = layout
        let (library, downloads) = makeStores()
        model = ReaderModel(series: series, chapter: DemoSource.chapters(0)[5], library: library, downloads: downloads, savesNext: false)
        controller = PagesController(model: model)
        model.load()
        for _ in 0..<100 where model.pages.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.pages.count == 12)
        window.rootViewController = controller
        window.isHidden = false
        await update()
    }

    func update() async {
        controller.apply(pages: model.pages, generation: model.generation, margin: margin, mode: mode, jump: model.jump)
        window.layoutIfNeeded()
        // Lets page shapes that have arrived be applied.
        try? await Task.sleep(for: .milliseconds(60))
        window.layoutIfNeeded()
    }
    func resize(_ size: CGSize) async {
        window.frame.size = size
        await update()
    }
    /// Where the kept place is on screen, measured from the top. Should be 0 unless it's past the last screenful.
    var drift: CGFloat {
        let frame = controller.layout.frames[controller.place.page]
        let wanted = frame.minY + frame.height * controller.place.fraction
        let limit = max(0, controller.collection.contentSize.height - controller.collection.bounds.height)
        return controller.collection.contentOffset.y - min(wanted, limit)
    }
    func scroll(to y: CGFloat) {
        controller.isGuided = true
        controller.collection.contentOffset.y = y
        controller.isGuided = false
    }
}

@MainActor @Suite(.serialized) struct ReaderPlaceTests {
    @Test func foldingAndUnfoldingKeepsTheExactLine() async throws {
        let bench = try await Bench()
        bench.scroll(to: 5230)
        let start = bench.controller.place
        #expect(start.page > 2 && start.fraction > 0)
        for _ in 0..<3 {
            for size in [Bench.folded, CGSize(width: 951, height: 669), Bench.unfolded] {
                await bench.resize(size)
                #expect(bench.controller.place == start)
                #expect(abs(bench.drift) < 1)
            }
        }
    }

    @Test func theLastPageIsKeptWhenItStopsFitting() async throws {
        let bench = try await Bench()
        bench.model.scrub(to: 11)
        await bench.update()
        let start = bench.controller.place
        #expect(start.page == 11)
        await bench.resize(CGSize(width: 466, height: 4000))
        #expect(bench.controller.place == start)
        await bench.resize(Bench.folded)
        #expect(bench.controller.place == start)
        #expect(abs(bench.drift) < 1)
    }

    @Test func positionChangesYouDidNotMakeArePutBack() async throws {
        let bench = try await Bench()
        bench.scroll(to: 5230)
        let start = bench.controller.place
        bench.controller.collection.contentOffset.y = 900
        await bench.update()
        #expect(bench.controller.place == start)
        #expect(abs(bench.drift) < 1)
    }

    @Test func pagesArrivingAboveDoNotMoveTheLine() async throws {
        let bench = try await Bench()
        bench.model.scrub(to: 6)
        await bench.update()
        let start = bench.controller.place
        bench.controller.gotRatio(2.4, at: 1, generation: bench.model.generation)
        bench.controller.gotRatio(0.7, at: 2, generation: bench.model.generation)
        bench.controller.gotRatio(3.1, at: 3, generation: bench.model.generation)
        await bench.update()
        #expect(bench.controller.place == start)
        #expect(abs(bench.drift) < 1)
    }

    @Test func aNewViewOpensWhereYouAre() async throws {
        let bench = try await Bench()
        bench.scroll(to: 6100)
        let start = bench.controller.place
        bench.controller = PagesController(model: bench.model)
        bench.window.rootViewController = bench.controller
        await bench.update()
        #expect(bench.controller.place == start)
        #expect(abs(bench.drift) < 1)
    }

    @Test func aJumpAndANewMarginTogetherBothApply() async throws {
        let bench = try await Bench()
        bench.margin = 45
        bench.model.scrub(to: 8)
        await bench.update()
        #expect(bench.controller.place == PagePlace(page: 8))
        #expect(bench.controller.layout.frames[8].minX == 45)
        #expect(abs(bench.drift) < 1)
    }

    @Test(arguments: [ReadingLayout.rightToLeft, .leftToRight])
    func pagesKeepTheLineAndFollowOnlyFinishedSwipes(layout: ReadingLayout) async throws {
        let bench = try await Bench(layout: layout)
        bench.scroll(to: 5230)
        let start = bench.controller.place
        bench.mode = .pages
        await bench.update()
        let view = bench.controller.collection
        let step: CGFloat = layout == .rightToLeft ? -1 : 1
        let home = view.contentOffset.x
        #expect(home == CGFloat(layout == .rightToLeft ? bench.controller.layout.frames.count - 1 - start.page : start.page) * view.bounds.width)
        // Past halfway, then back again.
        view.contentOffset.x = home + step * view.bounds.width * 0.6
        #expect(bench.model.page == start.page)
        view.contentOffset.x = home
        bench.controller.landed()
        #expect(bench.controller.place == start)
        bench.mode = .scroll
        await bench.update()
        #expect(bench.controller.place == start)
        let drift = bench.drift
        #expect(abs(drift) < 1, "off by \(drift)")
        // A finished swipe.
        bench.mode = .pages
        await bench.update()
        view.contentOffset.x = home + step * view.bounds.width
        bench.controller.landed()
        #expect(bench.model.page == start.page + 1)
        await bench.resize(Bench.folded)
        #expect(bench.controller.place.page == start.page + 1)
    }
}

@MainActor struct SavingTests {
    @Test func aLateSaveCannotUndoANewerOne() async {
        let (library, _) = makeStores()
        let series = DemoSource.series(1), chapter = DemoSource.chapters(1)[0]
        let now = Date.now
        #expect(await library.mark(ReadMark(page: 7, pageCount: 12, updatedAt: now), chapter: chapter, series: series))
        #expect(await library.mark(ReadMark(page: 2, pageCount: 12, updatedAt: now.addingTimeInterval(-5)), chapter: chapter, series: series))
        #expect(library.records[series.key]?.marks[chapter.id]?.page == 7)
    }

    @Test func aDamagedProgressFileSurvivesARefresh() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let series = DemoSource.series(1)
        let file = folder.appending(path: "series/\(series.key.fileName).json")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let damaged = Data("{\"marks\":{\"a\"".utf8)
        try damaged.write(to: file)
        let library = LibraryStore(folder: folder, sources: SourceRegistry(all: [DemoSource()]))
        try await library.refresh(series)
        #expect(try Data(contentsOf: file) == damaged)
        #expect(library.problem != nil)
    }

    @Test func aDownloadWithAMissingPageIsNotOffered() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let sources = SourceRegistry(all: [DemoSource()])
        let series = DemoSource.series(2), chapter = DemoSource.chapters(2)[0]
        let first = DownloadStore(folder: folder, sources: sources)
        first.download(series, [chapter])
        for _ in 0..<200 where first.state(series, chapter) != .saved { try await Task.sleep(for: .milliseconds(50)) }
        let saved = try #require(first.pages(series, chapter))
        #expect(saved.pages.count == 12)

        let again = DownloadStore(folder: folder, sources: sources)
        await again.load()
        #expect(again.state(series, chapter) == .saved)

        try FileManager.default.removeItem(at: #require(saved.pages[5].request.url))
        let broken = DownloadStore(folder: folder, sources: sources)
        await broken.load()
        #expect(broken.state(series, chapter) == .none)
    }
}
