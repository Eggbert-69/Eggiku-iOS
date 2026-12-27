import EggikuSourceAPI
import Observation
import SwiftUI

@Observable
final class ReaderModel {
    struct Jump: Equatable {
        var id = 0
        var place = PagePlace()
    }

    let series: Series
    private(set) var chapter: Chapter
    private(set) var pages: [PageImage] = []
    /// Goes up each time a different set of pages is shown.
    private(set) var generation = 0
    private(set) var jump = Jump()
    private(set) var page = 0
    private(set) var problem: String?
    private(set) var older: Chapter?
    private(set) var newer: Chapter?
    var showsControls = true

    @ObservationIgnored private var place = PagePlace()
    @ObservationIgnored private var reachedEnd = false
    @ObservationIgnored private var moved = false
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let savesNext: Bool
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    init(series: Series, chapter: Chapter, library: LibraryStore, downloads: DownloadStore, savesNext: Bool) {
        self.series = series
        self.chapter = chapter
        self.library = library
        self.downloads = downloads
        self.savesNext = savesNext
    }

    func toggleControls() { withAnimation(Motion.quick) { showsControls.toggle() } }
    func hideControls() { if showsControls { withAnimation(Motion.quick) { showsControls = false } } }

    func load() {
        loadTask?.cancel()
        loadTask = Task { await loadPages() }
    }

    private func loadPages() async {
        problem = nil
        let chapter = chapter
        let record = await library.record(for: series)
        let list = record.readable
        if let index = list.firstIndex(where: { $0.id == chapter.id }) {
            newer = index > 0 ? list[index - 1] : nil
            older = index + 1 < list.count ? list[index + 1] : nil
        }
        do {
            let set = try await pageSet(chapter)
            guard !Task.isCancelled else { return }
            guard !set.pages.isEmpty else { throw SourceError.noPages }
            let mark = record.marks[chapter.id]
            place = mark.map { $0.finished ? PagePlace() : PagePlace(page: min($0.page, set.pages.count - 1), fraction: $0.offset) } ?? PagePlace()
            reachedEnd = false
            moved = false
            page = place.page
            jump = Jump(id: jump.id + 1, place: place)
            pages = set.pages
            generation += 1
        } catch is CancellationError {
        } catch { if !Task.isCancelled { problem = error.plainMessage } }
    }

    /// A saved copy first, so reading works with no signal.
    private func pageSet(_ chapter: Chapter) async throws -> PageSet {
        if let saved = downloads.pages(series, chapter) { return saved }
        guard let source = library.sources.source(series.sourceID) else { throw SourceError.notFound }
        return try await source.pages(chapterID: chapter.id)
    }

    /// Page addresses run out, so a failed page asks for new ones. Your place doesn't change.
    func renewPages() async {
        let chapter = chapter
        guard let set = try? await pageSet(chapter), chapter.id == self.chapter.id, set.pages.count == pages.count else { return }
        pages = set.pages
    }

    func report(_ report: ImageReport) async {
        await library.sources.source(series.sourceID)?.reportImage(report)
    }

    func open(_ next: Chapter) {
        let leaving = finishSaving()
        Task { await leaving?.value }
        chapter = next
        pages = []
        page = 0
        generation += 1
        load()
    }

    /// Called by the slider.
    func scrub(to page: Int) {
        guard page != self.page, pages.indices.contains(page) else { return }
        self.page = page
        place = PagePlace(page: page)
        moved = true
        jump = Jump(id: jump.id + 1, place: place)
        saveSoon()
    }

    func moved(to place: PagePlace, atEnd: Bool) {
        self.place = place
        moved = true
        if atEnd { reachedEnd = true }
        // Changing state during a layout pass isn't allowed, so only publish real page changes.
        if page != place.page { page = place.page }
        saveSoon()
    }

    private func saveSoon() {
        guard saveTask == nil else { return }
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            saveTask = nil
            await finishSaving()?.value
        }
    }

    @discardableResult
    func finishSaving() -> Task<Void, Never>? {
        guard moved, !pages.isEmpty else { return nil }
        moved = false
        let mark = ReadMark(page: place.page, offset: place.fraction, pageCount: pages.count, finished: reachedEnd)
        let chapter = chapter
        return Task {
            await library.mark(mark, chapter: chapter, series: series)
            if savesNext, library.contains(series.key) {
                downloads.download(series, library.upcoming(series.key, count: 4), automatic: true)
            }
        }
    }
}
