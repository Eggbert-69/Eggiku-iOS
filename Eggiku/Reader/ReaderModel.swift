import EggikuSourceAPI
import Observation
import SwiftUI
import UIKit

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
    var showsOptions = false

    /// Where you are now. `jump` is only a request to go somewhere.
    @ObservationIgnored private(set) var place = PagePlace()
    @ObservationIgnored private var reachedEnd = false
    @ObservationIgnored private var clock = ReadClock()
    /// When you last moved. Cleared only once that move is safely saved.
    @ObservationIgnored private var movedAt: Date?
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let savesNext: Bool
    @ObservationIgnored private let deletesRead: Bool
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var renewing: (id: String, task: Task<Void, Never>)?
    /// The next chapter's pages, fetched once you reach the end so it opens straight away.
    @ObservationIgnored private var ready: (id: String, task: Task<PageSet, any Error>)?

    init(series: Series, chapter: Chapter, library: LibraryStore, downloads: DownloadStore, savesNext: Bool, deletesRead: Bool = false) {
        self.series = series
        self.chapter = chapter
        self.library = library
        self.downloads = downloads
        self.savesNext = savesNext
        self.deletesRead = deletesRead
    }

    var hasMoved: Bool { movedAt != nil }

    /// A tap on the page. With the options open, it only closes them.
    func toggleControls() {
        clock.ping()
        if showsOptions { showsOptions = false; return }
        withAnimation(Motion.quick) { showsControls.toggle() }
    }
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
            let early = ready?.id == chapter.id ? ready?.task : nil
            ready = nil
            var fetched = try? await early?.value
            // Page addresses run out, so ones fetched a while ago aren't used.
            if let set = fetched, set.fetchedAt.timeIntervalSinceNow < -300 { fetched = nil }
            let set = if let fetched { fetched } else { try await pageSet(chapter) }
            guard !Task.isCancelled else { return }
            guard !set.pages.isEmpty else { throw SourceError.noPages }
            let mark = record.marks[chapter.id]
            place = mark.map { $0.finished ? PagePlace() : PagePlace(page: min($0.page, set.pages.count - 1), fraction: $0.offset) } ?? PagePlace()
            reachedEnd = false
            movedAt = nil
            page = place.page
            jump = Jump(id: jump.id + 1, place: place)
            pages = set.pages
            generation += 1
            clock.start()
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
        // Several pages often fail together. They wait for the same new addresses.
        let id = chapter.id
        if let renewing, renewing.id == id { return await renewing.task.value }
        let task = Task { await fetchNewAddresses() }
        renewing = (id, task)
        await task.value
        if renewing?.id == id { renewing = nil }
    }

    private func fetchNewAddresses() async {
        let chapter = chapter
        // A saved copy that has lost pages is dropped, so the pages come from the source again.
        await downloads.check(series, chapter)
        guard let set = try? await pageSet(chapter), chapter.id == self.chapter.id, set.isSameChapter(as: pages) else { return }
        pages = set.pages
    }

    func report(_ report: ImageReport) async {
        await library.sources.source(series.sourceID)?.reportImage(report)
    }

    /// Saves your place. If you chose to, also deletes the download of a chapter you've just read to the end.
    func leave() {
        pauseClock()
        let saving = finishSaving(), chapter = chapter
        guard deletesRead, reachedEnd else { return }
        Task {
            // If your place couldn't be saved, the download stays.
            guard await saving?.value != false else { return }
            guard library.records[series.key]?.marks[chapter.id]?.finished == true,
                  let item = downloads.saved.first(where: { $0.series.key == series.key && $0.chapter.id == chapter.id }) else { return }
            downloads.delete(item)
        }
    }

    func open(_ next: Chapter) {
        leave()
        reachedEnd = false
        chapter = next
        pages = []
        page = 0
        place = PagePlace()
        generation += 1
        load()
    }

    /// Called by the slider.
    func scrub(to page: Int) {
        guard page != self.page, pages.indices.contains(page) else { return }
        clock.ping()
        self.page = page
        place = PagePlace(page: page)
        movedAt = .now
        jump = Jump(id: jump.id + 1, place: place)
        saveSoon()
    }

    func moved(to place: PagePlace, atEnd: Bool) {
        clock.ping()
        self.place = place
        movedAt = .now
        if atEnd { reachedEnd = true; prepareNext() }
        // Changing state during a layout pass isn't allowed, so only publish real page changes.
        if page != place.page { page = place.page }
        saveSoon()
    }

    /// You came back to the app with a chapter open.
    func resumeClock() { if !pages.isEmpty, !clock.isRunning { clock.start() } }

    /// Stops counting, and keeps the time for this chapter.
    func pauseClock() {
        let seconds = clock.stop(), chapter = chapter
        guard seconds >= 1 else { return }
        let time = UIApplication.shared.beginBackgroundTask()
        Task {
            await library.addTime(seconds, chapter: chapter, series: series)
            UIApplication.shared.endBackgroundTask(time)
        }
    }

    private func prepareNext() {
        guard let newer, ready?.id != newer.id else { return }
        ready = (newer.id, Task { try await pageSet(newer) })
    }

    private func saveSoon() {
        guard saveTask == nil else { return }
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            saveTask = nil
            _ = await finishSaving()?.value
        }
    }

    @discardableResult
    func finishSaving() -> Task<Bool, Never>? {
        guard let movedAt, !pages.isEmpty else { return nil }
        let mark = ReadMark(page: place.page, offset: place.fraction, pageCount: pages.count, finished: reachedEnd, updatedAt: movedAt)
        let chapter = chapter
        // Asks iOS for a moment to finish if you're leaving the app.
        let time = UIApplication.shared.beginBackgroundTask()
        return Task {
            defer { UIApplication.shared.endBackgroundTask(time) }
            guard await library.mark(mark, chapter: chapter, series: series) else { return false }
            if self.chapter.id == chapter.id, self.movedAt == movedAt { self.movedAt = nil }
            if savesNext, library.contains(series.key) {
                downloads.download(series, library.upcoming(series.key, count: 4), automatic: true)
            }
            return true
        }
    }
}

#if DEBUG
extension ReaderModel {
    func goToEnd() {
        place = PagePlace(page: max(0, pages.count - 1), fraction: 1)
        jump = Jump(id: jump.id + 1, place: place)
    }
}
#endif

extension PageSet {
    /// New addresses must be for the same pages, or your place would point at the wrong one.
    nonisolated func isSameChapter(as old: [PageImage]) -> Bool {
        guard pages.count == old.count else { return false }
        return zip(pages, old).allSatisfy { new, old in
            guard let a = new.request.url, let b = old.request.url, a.scheme == b.scheme, !a.isFileURL else { return true }
            return a.lastPathComponent == b.lastPathComponent
        }
    }
}
