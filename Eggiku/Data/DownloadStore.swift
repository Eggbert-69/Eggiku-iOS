import EggikuSourceAPI
import EggikuSuwayomi
import Foundation
import Network
import Observation

nonisolated struct DownloadedChapter: Codable, Hashable, Identifiable, Sendable {
    var series: Series
    var chapter: Chapter
    var files: [String]
    var sizes: [Int]
    var bytes: Int { sizes.reduce(0, +) }
    var savedAt: Date
    var id: String { "\(series.sourceID)/\(chapter.id)" }
}

/// Saves whole chapters on the phone. A chapter counts as saved only when every page is there.
@Observable
final class DownloadStore {
    enum State: Equatable { case none, waiting, saving(Double), saved, failed }

    private struct Job: Equatable {
        var series: Series
        var chapter: Chapter
        var automatic: Bool
        var id: String { "\(series.sourceID)/\(chapter.id)" }
    }

    private(set) var saved: [DownloadedChapter] = []
    private var queue: [Job] = []
    private var current: (id: String, progress: Double)?
    private var failed: Set<String> = []
    private(set) var onWiFi = false
    private(set) var problem: String?

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let sources: SourceRegistry
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let session: URLSession
    /// For automatic downloads. iOS itself keeps these off cellular, even if Wi-Fi drops partway.
    @ObservationIgnored private let wifiSession: URLSession

    init(folder: URL, sources: SourceRegistry) {
        self.folder = folder
        self.sources = sources
        let setup = URLSessionConfiguration.ephemeral
        setup.httpCookieStorage = nil
        setup.timeoutIntervalForRequest = 45
        session = URLSession(configuration: setup)
        setup.allowsCellularAccess = false
        setup.allowsExpensiveNetworkAccess = false
        setup.allowsConstrainedNetworkAccess = false
        wifiSession = URLSession(configuration: setup)
    }

    var totalBytes: Int { saved.reduce(0) { $0 + $1.bytes } }

    func load() async {
        saved = await Self.readSaved(folder)
        monitor.pathUpdateHandler = { [weak self] path in
            // Personal hotspots count as expensive, so they're treated like cellular.
            let good = path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive
            Task { @MainActor in
                self?.onWiFi = good
                if good { self?.start() }
            }
        }
        monitor.start(queue: .global(qos: .utility))
    }

    func state(_ series: Series, _ chapter: Chapter) -> State {
        // Your own files are already on the phone.
        if series.sourceID == LocalSource.sourceID { return .saved }
        let id = "\(series.sourceID)/\(chapter.id)"
        if saved.contains(where: { $0.id == id }) { return .saved }
        if let current, current.id == id { return .saving(current.progress) }
        if queue.contains(where: { $0.id == id }) { return .waiting }
        return failed.contains(id) ? .failed : .none
    }

    func pages(_ series: Series, _ chapter: Chapter) -> PageSet? {
        // Pages from a home server open only for the account they came from.
        if series.sourceID.hasPrefix(SuwayomiSource.prefix), sources.source(series.sourceID) == nil,
           HomeAccess.shared.connection(series.sourceID.split(separator: ".").dropFirst().first.map(String.init)) == nil { return nil }
        guard let item = saved.first(where: { $0.id == "\(series.sourceID)/\(chapter.id)" }) else { return nil }
        let place = Self.place(folder, series, chapter)
        let pages = item.files.enumerated().map { PageImage(index: $0.offset, request: URLRequest(url: place.appending(path: $0.element))) }
        return PageSet(pages: pages, fetchedAt: item.savedAt)
    }

    func download(_ series: Series, _ chapters: [Chapter], automatic: Bool = false) {
        for chapter in chapters where chapter.externalURL == nil {
            let state = state(series, chapter)
            guard state == .none || (state == .failed && !automatic) else { continue }
            let job = Job(series: series, chapter: chapter, automatic: automatic)
            failed.remove(job.id)
            // What you ask for goes ahead of what's fetched for later.
            if automatic { queue.append(job) } else { queue.insert(job, at: queue.firstIndex(where: \.automatic) ?? queue.count) }
        }
        start()
    }

    func delete(_ item: DownloadedChapter) {
        // Moved aside first, so downloading it again right away can't be caught by the clean-up.
        let place = Self.place(folder, item.series, item.chapter)
        let trash = folder.appending(path: "\(Self.trashName)\(UUID().uuidString)")
        do { try FileManager.default.moveItem(at: place, to: trash) } catch {
            guard !FileManager.default.fileExists(atPath: place.path(percentEncoded: false)) else {
                problem = "A download couldn't be deleted. Try again."
                return
            }
        }
        problem = nil
        saved.removeAll { $0.id == item.id }
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: trash) }
    }

    /// Drops a saved chapter if any of its pages are gone or damaged.
    func check(_ series: Series, _ chapter: Chapter) async {
        guard let item = saved.first(where: { $0.id == "\(series.sourceID)/\(chapter.id)" }) else { return }
        if await !Self.isWhole(item, Self.place(folder, series, chapter), deep: true) { delete(item) }
    }

    private func start() {
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task {
            while let index = queue.firstIndex(where: { !$0.automatic || onWiFi }) {
                let job = queue.remove(at: index)
                current = (job.id, 0)
                do { saved.append(try await save(job)) } catch SourceError.rateLimited(let date) {
                    // Everything else would be refused too, so pause and carry on afterwards.
                    queue.insert(job, at: 0)
                    let pause = min(600, max(5, date?.timeIntervalSinceNow ?? 60))
                    try? await Task.sleep(for: .seconds(pause))
                } catch SourceError.offline where job.automatic {
                    // Lost Wi-Fi: keep it for later instead of calling it failed.
                    queue.append(job)
                    try? await Task.sleep(for: .seconds(15))
                } catch { failed.insert(job.id) }
                current = nil
            }
            worker = nil
        }
    }

    private func save(_ job: Job) async throws -> DownloadedChapter {
        guard let source = sources.source(job.series.sourceID) else { throw SourceError.notFound }
        let place = Self.place(folder, job.series, job.chapter)
        var set = try await source.pages(chapterID: job.chapter.id)
        var files: [String] = []
        var sizes: [Int] = []
        // A count that doesn't match what the source listed is asked for once more before it's believed.
        if job.chapter.pageCount > 0, set.pages.count != job.chapter.pageCount {
            let second = try await source.pages(chapterID: job.chapter.id)
            guard second.isSameChapter(as: set.pages) else { throw SourceError.badResponse }
            set = second
        }
        var renewed = false
        func renew() async throws {
            let newer = try await source.pages(chapterID: job.chapter.id)
            guard newer.isSameChapter(as: set.pages) else { throw SourceError.badResponse }
            set = newer
        }
        for index in set.pages.indices {
            // Page addresses run out after about 15 minutes.
            if set.fetchedAt.timeIntervalSinceNow < -600 { try await renew() }
            var data: Data?
            var last: any Error = SourceError.serverUnavailable
            for attempt in 0..<3 where data == nil {
                if job.automatic, !onWiFi { throw SourceError.offline }
                if attempt > 0 { try await Task.sleep(for: .seconds(2 * attempt)) }
                do {
                    data = try await ImageLoader.fetch(set.pages[index].request, job.automatic ? wifiSession : session) { await source.reportImage($0) }
                } catch ImageLoader.Failure.badStatus(let status) where [403, 404, 410].contains(status) {
                    // The address may have run out early. New ones are asked for once per chapter.
                    if renewed { throw SourceError.notFound }
                    renewed = true
                    try await renew()
                } catch ImageLoader.Failure.badStatus(401) { throw SourceError.blocked
                } catch ImageLoader.Failure.badStatus(429) { throw SourceError.rateLimited(retryAt: nil)
                } catch is CancellationError { throw CancellationError() } catch { last = error }
            }
            guard let data else {
                let offline = (last as? URLError)?.isOffline == true || (last as? SourceError) == .offline
                throw offline ? SourceError.offline : SourceError.serverUnavailable
            }
            let name = "\(index).img"
            try await Self.write(data, place.appending(path: name))
            files.append(name)
            sizes.append(data.count)
            current = (job.id, Double(index + 1) / Double(set.pages.count))
        }
        guard !files.isEmpty else { throw SourceError.noPages }
        let item = DownloadedChapter(series: job.series, chapter: job.chapter, files: files, sizes: sizes, savedAt: .now)
        // Written last: without this file the chapter isn't counted as saved.
        try await Self.write(try JSONEncoder().encode(item), place.appending(path: "chapter.json"))
        return item
    }

    // MARK: Files

    private nonisolated static let trashName = "removed-"

    private nonisolated static func place(_ folder: URL, _ series: Series, _ chapter: Chapter) -> URL {
        folder.appending(path: series.key.fileName).appending(path: SeriesKey(sourceID: series.sourceID, seriesID: chapter.id).fileName)
    }

    @concurrent private nonisolated static func write(_ data: Data, _ url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    @concurrent private nonisolated static func isWhole(_ item: DownloadedChapter, _ place: URL, deep: Bool) async -> Bool {
        isWholeNow(item, place, deep: deep)
    }

    /// Every page must be there at its full size. A deep check also opens each picture.
    private nonisolated static func isWholeNow(_ item: DownloadedChapter, _ place: URL, deep: Bool) -> Bool {
        guard !item.files.isEmpty, item.files.count == item.sizes.count else { return false }
        return item.files.indices.allSatisfy { index in
            guard item.files[index] == "\(index).img" else { return false }
            let url = place.appending(path: item.files[index])
            guard item.sizes[index] > 0, (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize == item.sizes[index] else { return false }
            return !deep || (try? Data(contentsOf: url)).map(ImageLoader.isComplete) == true
        }
    }

    @concurrent private nonisolated static func readSaved(_ folder: URL) async -> [DownloadedChapter] {
        let files = FileManager.default
        try? files.createDirectory(at: folder, withIntermediateDirectories: true)
        // These can be downloaded again, so they stay out of iCloud backups.
        var root = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        var found: [DownloadedChapter] = []
        for series in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] {
            // Deleted last time, but the app closed before it was cleaned up.
            if series.lastPathComponent.hasPrefix(trashName) { try? files.removeItem(at: series); continue }
            for chapter in (try? files.contentsOfDirectory(at: series, includingPropertiesForKeys: nil)) ?? [] {
                let manifest = chapter.appending(path: "chapter.json")
                let data = try? Data(contentsOf: manifest)
                // There but not readable right now, for example while the phone is locked. Leave it alone.
                if data == nil, files.fileExists(atPath: manifest.path(percentEncoded: false)) { continue }
                if let data,
                   let item = try? JSONDecoder().decode(DownloadedChapter.self, from: data), isWholeNow(item, chapter, deep: false),
                   place(folder, item.series, item.chapter).pathComponents.suffix(2) == chapter.pathComponents.suffix(2) {
                    found.append(item)
                } else {
                    // Unfinished or damaged. It can be downloaded again.
                    try? files.removeItem(at: chapter)
                }
            }
        }
        return found.sorted { $0.savedAt < $1.savedAt }
    }
}
