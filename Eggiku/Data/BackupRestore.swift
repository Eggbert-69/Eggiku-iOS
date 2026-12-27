import EggikuBackup
import EggikuFiles
import EggikuSourceAPI
import Foundation
import Observation

/// Brings a few series over from an Eggiku for Android backup. Only you choose which, and the file is only read.
@Observable
final class BackupRestore {
    enum Result: Equatable { case waiting, working, restored, skipped(String) }

    private(set) var choices: BackupChoices?
    private(set) var results: [String: Result] = [:]
    private(set) var isReading = false
    private(set) var isRestoring = false
    private(set) var problem: String?
    /// Starts empty every time.
    private(set) var picked: Set<String> = []

    var isFull: Bool { picked.count >= SafeSeries.limit }

    func pick(_ id: String, _ on: Bool) {
        if !on { picked.remove(id) } else if !isFull { picked.insert(id) }
    }

    func open(_ url: URL) async {
        isReading = true
        choices = nil
        picked = []
        results = [:]
        problem = nil
        defer { isReading = false }
        do { choices = try await Self.read(url) } catch { problem = "This file couldn't be read as an Eggiku backup. Nothing was changed." }
    }

    @concurrent private nonisolated static func read(_ url: URL) async throws -> BackupChoices {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        var problem: NSError?
        var result: Swift.Result<BackupChoices, any Error> = .failure(CocoaError(.fileReadUnknown))
        // Waits for files that Drive or iCloud still have to fetch.
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { place in
            result = Swift.Result {
                let size = try place.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 200 << 20 else { throw BackupError.tooLarge }
                return BackupChoices(try AndroidBackup(data: Gzip.unpack(Data(contentsOf: place))))
            }
        }
        if let problem { throw problem }
        return try result.get()
    }

    func restorePicked(into library: LibraryStore) async {
        guard !isRestoring, let choices, let source = library.sources.source(SafeSeries.sourceID) else { return }
        isRestoring = true
        defer { isRestoring = false }
        let titles = choices.titles.filter { picked.contains($0.id) && results[$0.id] != .restored }
        for title in titles { results[title.id] = .waiting }
        for title in titles {
            results[title.id] = .working
            results[title.id] = await restore(title, from: source, into: library)
            if results[title.id] == .restored { picked.remove(title.id) }
        }
    }

    private func restore(_ title: BackupChoices.Title, from source: any ComicSource, into library: LibraryStore) async -> Result {
        let series: Series
        do { series = try await source.series(id: title.id) } catch SourceError.notFound { return .skipped("No longer on MangaDex") } catch { return .skipped(error.plainMessage) }
        guard series.id == title.id, SafeSeries.isSafe(series) else { return .skipped("Not confirmed safe") }
        guard await library.restore(series, marks: Self.marks(title), categories: title.categories, lastRead: title.history.values.max()) else {
            return .skipped("Couldn't be saved")
        }
        // The chapter list can also load later, when you open the series.
        try? await library.refresh(series)
        return .restored
    }

    static func marks(_ title: BackupChoices.Title) -> [String: ReadMark] {
        var marks: [String: ReadMark] = [:]
        for chapter in title.chapters where chapter.hasProgress {
            guard let id = AndroidMangaDex.chapterID(chapter.url) else { continue }
            let read = min(.now, max(Date(timeIntervalSince1970: 0), title.history[chapter.url] ?? chapter.changedAt))
            marks[id] = ReadMark(page: chapter.read ? 0 : chapter.lastPageRead, finished: chapter.read, updatedAt: read)
        }
        return marks
    }
}
