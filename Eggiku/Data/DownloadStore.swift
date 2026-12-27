import EggikuSourceAPI
import Foundation
import Network
import Observation

nonisolated struct DownloadedChapter: Codable, Hashable, Identifiable, Sendable {
    var series: Series
    var chapter: Chapter
    var files: [String]
    var bytes: Int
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

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let sources: SourceRegistry
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private let monitor = NWPathMonitor()
    @ObservationIgnored private let session: URLSession

    init(folder: URL, sources: SourceRegistry) {
        self.folder = folder
        self.sources = sources
        let setup = URLSessionConfiguration.ephemeral
        setup.httpCookieStorage = nil
        setup.timeoutIntervalForRequest = 45
        session = URLSession(configuration: setup)
    }

    var totalBytes: Int { saved.reduce(0) { $0 + $1.bytes } }

    func load() async {
        monitor.pathUpdateHandler = { [weak self] path in
            // Personal hotspots count as expensive, so they're treated like cellular.
            let good = path.status == .satisfied && path.usesInterfaceType(.wifi) && !path.isExpensive
            Task { @MainActor in
                self?.onWiFi = good
                if good { self?.start() }
            }
        }
        monitor.start(queue: .global(qos: .utility))
        saved = await Self.readSaved(folder)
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
        saved.removeAll { $0.id == item.id }
        let place = Self.place(folder, item.series, item.chapter)
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: place) }
    }

    private func start() {
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task {
            while let index = queue.firstIndex(where: { !$0.automatic || onWiFi }) {
                let job = queue.remove(at: index)
                current = (job.id, 0)
                do { saved.append(try await save(job)) } catch { failed.insert(job.id) }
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
        var bytes = 0
        for index in set.pages.indices {
            // Page addresses run out after about 15 minutes.
            if set.fetchedAt.timeIntervalSinceNow < -600 {
                let newer = try await source.pages(chapterID: job.chapter.id)
                guard newer.pages.count == set.pages.count else { throw SourceError.badResponse }
                set = newer
            }
            var data: Data?
            for attempt in 0..<3 where data == nil {
                if attempt > 0 { try await Task.sleep(for: .seconds(2 * attempt)) }
                data = try? await ImageLoader.fetch(set.pages[index].request, session) { await source.reportImage($0) }
            }
            guard let data else { throw SourceError.serverUnavailable }
            let name = "\(index).img"
            try await Self.write(data, place.appending(path: name))
            files.append(name)
            bytes += data.count
            current = (job.id, Double(index + 1) / Double(set.pages.count))
        }
        guard !files.isEmpty else { throw SourceError.noPages }
        let item = DownloadedChapter(series: job.series, chapter: job.chapter, files: files, bytes: bytes, savedAt: .now)
        // Written last: without this file the chapter isn't counted as saved.
        try await Self.write(try JSONEncoder().encode(item), place.appending(path: "chapter.json"))
        return item
    }

    // MARK: Files

    private nonisolated static func place(_ folder: URL, _ series: Series, _ chapter: Chapter) -> URL {
        folder.appending(path: series.key.fileName).appending(path: SeriesKey(sourceID: series.sourceID, seriesID: chapter.id).fileName)
    }

    @concurrent private nonisolated static func write(_ data: Data, _ url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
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
            for chapter in (try? files.contentsOfDirectory(at: series, includingPropertiesForKeys: nil)) ?? [] {
                if let data = try? Data(contentsOf: chapter.appending(path: "chapter.json")),
                   let item = try? JSONDecoder().decode(DownloadedChapter.self, from: data) { found.append(item) }
            }
        }
        return found.sorted { $0.savedAt < $1.savedAt }
    }
}
