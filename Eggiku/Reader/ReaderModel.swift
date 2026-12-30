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
    /// This sitting, and the seconds in it from before the last pause.
    @ObservationIgnored private var session: ReadSession?
    @ObservationIgnored private var counted = 0.0
    @ObservationIgnored private var pausedAt = Date.distantPast
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// Seconds without a touch before time stops counting. Nil never stops.
    var idle: Double? {
        get { clock.idle }
        set { clock.idle = newValue }
    }
    /// When you last moved. Cleared only once that move is safely saved.
    @ObservationIgnored private var movedAt: Date?
    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let downloads: DownloadStore
    @ObservationIgnored private let savesNext: Bool
    @ObservationIgnored private let deletesRead: Bool
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// The strip is moving. Saving also updates the screens behind the reader, which is enough to drop frames.
    @ObservationIgnored var isScrolling = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var renewing: (id: String, task: Task<[PageImage], Never>)?
    /// The next chapter's pages, fetched while you're still reading this one.
    @ObservationIgnored private var ready: (id: String, task: Task<PageSet, any Error>)?
    @ObservationIgnored private var upNext: (chapter: Chapter, pages: PageSet)?
    @ObservationIgnored private var failedAt: Date?
    /// Called when the next chapter is ready, or couldn't be fetched.
    @ObservationIgnored var nextChanged: (() -> Void)?
    /// Chapters already in the strip, so they aren't fetched again.
    @ObservationIgnored private var joined: Set<String> = []
    /// Goes to a chapter that's already in the strip. Returns false if it isn't.
    @ObservationIgnored var goToJoined: ((Chapter) -> Bool)?
    /// Chapters you've read to the end since opening the reader.
    @ObservationIgnored private var finished: [Chapter] = []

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
        findNeighbours()
        do {
            let early = ready?.id == chapter.id ? ready?.task : nil
            (ready, upNext, failedAt) = (nil, nil, nil)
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
            joined = [chapter.id]
            generation += 1
            startSession()
        } catch is CancellationError {
        } catch { if !Task.isCancelled { problem = error.plainMessage } }
    }

    /// The chapter after any chapter, not just this one.
    func newer(than chapter: Chapter) -> Chapter? {
        let list = library.records[series.key]?.readable ?? []
        guard let index = list.firstIndex(where: { $0.id == chapter.id }), index > 0 else { return nil }
        return list[index - 1]
    }

    private func findNeighbours() {
        let list = library.records[series.key]?.readable ?? []
        guard let index = list.firstIndex(where: { $0.id == chapter.id }) else { return (newer, older) = (nil, nil) }
        newer = index > 0 ? list[index - 1] : nil
        older = index + 1 < list.count ? list[index + 1] : nil
    }

    /// You scrolled into a chapter that's already joined on. Nothing reloads.
    func flow(to next: Chapter, pages: [PageImage], place: PagePlace) {
        finishSaving()
        endSession()
        if reachedEnd { finished.append(chapter) }
        chapter = next
        self.pages = pages
        self.place = place
        page = place.page
        reachedEnd = false
        movedAt = .now
        (ready, upNext, failedAt) = (nil, nil, nil)
        findNeighbours()
        startSession()
        saveSoon()
    }

    /// A saved copy first, so reading works with no signal.
    private func pageSet(_ chapter: Chapter) async throws -> PageSet {
        if let saved = downloads.pages(series, chapter) { return saved }
        guard let source = library.sources.source(series.sourceID) else { throw SourceError.notFound }
        return try await source.pages(chapterID: chapter.id)
    }

    /// Page addresses run out, so a failed page asks for new ones. Your place doesn't change.
    func renewed(_ chapter: Chapter, _ old: [PageImage]) async -> [PageImage] {
        // Several pages often fail together. They wait for the same new addresses.
        if let renewing, renewing.id == chapter.id { return await renewing.task.value }
        let task = Task { await fetchNewAddresses(chapter, old) }
        renewing = (chapter.id, task)
        let new = await task.value
        if renewing?.id == chapter.id { renewing = nil }
        return new
    }

    private func fetchNewAddresses(_ chapter: Chapter, _ old: [PageImage]) async -> [PageImage] {
        // A saved copy that has lost pages is dropped, so the pages come from the source again.
        await downloads.check(series, chapter)
        guard let set = try? await pageSet(chapter), set.isSameChapter(as: old) else { return old }
        if chapter.id == self.chapter.id { pages = set.pages }
        return set.pages
    }

    func report(_ report: ImageReport) async {
        await library.sources.source(series.sourceID)?.reportImage(report)
    }

    /// Saves your place. If you chose to, also deletes the downloads of chapters you've just read to the end.
    func leave() {
        endSession()
        let saving = finishSaving(), done = reachedEnd ? finished + [chapter] : finished
        finished = []
        guard deletesRead, !done.isEmpty else { return }
        Task {
            // If your place couldn't be saved, the download stays.
            guard await saving?.value != false else { return }
            for chapter in done where library.records[series.key]?.marks[chapter.id]?.finished == true {
                if let item = downloads.saved.first(where: { $0.series.key == series.key && $0.chapter.id == chapter.id }) { downloads.delete(item) }
            }
        }
    }

    /// The reader has gone. Anything still loading is dropped, so it can't start the clock again.
    func close() {
        loadTask?.cancel()
        leave()
    }

    func open(_ next: Chapter) {
        if !pages.isEmpty, goToJoined?(next) == true { return }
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
        if atEnd { reachedEnd = true }
        // Halfway through is early enough that it's ready well before you are.
        if place.page * 2 >= pages.count { prepareNext() }
        // Changing state during a layout pass isn't allowed, so only publish real page changes.
        if page != place.page { page = place.page }
        saveSoon()
    }

    // MARK: Reading time

    var isCounting: Bool { clock.isRunning }
    var sitting: String? { session?.id }

    private func startSession() {
        endSession()
        session = ReadSession(chapter: chapter.id, number: chapter.number, title: chapter.title, start: .now)
        // Pages that arrive while you're in another app don't start anything until you're back.
        guard UIApplication.shared.applicationState != .background else { return pausedAt = .now }
        clock.start()
        tick()
    }

    /// You came back to the app with a chapter open. After more than five minutes away it's a new sitting.
    func resumeClock(_ now: Date = .now) {
        guard !pages.isEmpty, !clock.isRunning else { return }
        guard session != nil, now.timeIntervalSince(pausedAt) < 300 else { return startSession() }
        clock.start()
        tick()
    }

    /// The app isn't in front any more, so nothing counts until it's back.
    func pauseClock() {
        guard clock.isRunning else { return }
        counted += clock.stop()
        pausedAt = .now
        ticker?.cancel()
        keepTime(done: true)
    }

    private func endSession() {
        pauseClock()
        (session, counted) = (nil, 0)
    }

    /// Saves every few seconds, so being closed suddenly loses almost nothing.
    private func tick() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await self?.untilStill()
                guard !Task.isCancelled else { return }
                self?.keepTime(done: false)
            }
        }
    }

    private func keepTime(done: Bool) {
        guard var session else { return }
        let seconds = counted + clock.seconds()
        // Nothing new while you're away from the page.
        guard done || seconds > session.seconds + 0.5 else { return }
        session.seconds = seconds
        self.session = session
        let time = done ? UIApplication.shared.beginBackgroundTask() : .invalid
        Task {
            await library.keep(session, series: series, done: done)
            if done { UIApplication.shared.endBackgroundTask(time) }
        }
    }

    /// After a failure it waits 10 seconds before trying by itself. Your own tap always tries.
    func prepareNext(asked: Bool = false) {
        guard let newer, !joined.contains(newer.id), ready?.id != newer.id, asked || failedAt.map({ $0.timeIntervalSinceNow < -10 }) ?? true else { return }
        let task = Task { try await pageSet(newer) }
        ready = (newer.id, task)
        failedAt = nil
        Task {
            let set = try? await task.value
            guard ready?.id == newer.id else { return }
            if let set, !set.pages.isEmpty { upNext = (newer, set) } else { (ready, failedAt) = (nil, .now) }
            nextChanged?()
        }
    }

    func didJoin(_ chapter: Chapter) { joined.insert(chapter.id) }

    var nextFailed: Bool { failedAt != nil }

    /// The next chapter, if its pages are here and their addresses are recent.
    func takeNext() -> (chapter: Chapter, pages: [PageImage])? {
        guard let upNext, upNext.chapter.id == newer?.id else { return nil }
        if upNext.pages.fetchedAt.timeIntervalSinceNow < -300, upNext.pages.pages.first?.request.url?.isFileURL != true {
            (ready, self.upNext) = (nil, nil)
            return nil
        }
        return (upNext.chapter, upNext.pages.pages)
    }

    /// Waits for the scrolling to stop, but never more than ten seconds. Leaving the reader or the app saves at once anyway.
    private func untilStill() async {
        for _ in 0..<50 where isScrolling && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
    }

    private func saveSoon() {
        guard saveTask == nil else { return }
        saveTask = Task {
            try? await Task.sleep(for: .seconds(2))
            await untilStill()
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
