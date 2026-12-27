import EggikuBackup
import EggikuFiles
import EggikuSourceAPI
import Foundation
import Observation

/// Brings series over from an Eggiku for Android backup. Nothing happens until you tap Restore, and the file is only read.
@Observable
final class BackupRestore {
    enum Result: Equatable { case waiting, working, restored, skipped(String) }

    private(set) var choices: BackupChoices?
    private(set) var results: [String: Result] = [:]
    private(set) var isReading = false
    private(set) var isRestoring = false
    private(set) var problem: String?
    /// Starts with everything that matched.
    private(set) var picked: Set<String> = []

    var restoredCount: Int { results.values.count { $0 == .restored } }

    func pick(_ ids: [String], _ on: Bool) {
        for id in ids where results[id] != .restored {
            if on { picked.insert(id) } else { picked.remove(id) }
        }
    }

    func open(_ url: URL) async {
        isReading = true
        choices = nil
        picked = []
        results = [:]
        problem = nil
        defer { isReading = false }
        do {
            let found = try await Self.read(url)
            choices = found
            picked = Set(found.titles.map(\.id))
        } catch { problem = "This file couldn't be read as an Eggiku backup. Nothing was changed." }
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
        for start in stride(from: 0, to: titles.count, by: 100) {
            let group = titles[start..<min(start + 100, titles.count)]
            for title in group { results[title.id] = .working }
            let found: [String: Series]
            do { found = Dictionary(try await source.series(ids: group.map(\.id)).map { ($0.id, $0) }) { first, _ in first } } catch {
                // The rest would fail too. They stay picked, so tapping Restore again carries on from here.
                for title in titles[start...] { results[title.id] = .skipped(error.plainMessage) }
                return
            }
            var arrivals: [LibraryStore.Arrival] = []
            for title in group {
                if let series = found[title.id], SafeSeries.isSafe(series) {
                    arrivals.append(LibraryStore.Arrival(series: series, marks: Self.marks(title), categories: title.categories, lastRead: title.history.values.max()))
                } else {
                    results[title.id] = .skipped(found[title.id] == nil ? "No longer on MangaDex" : "Not confirmed safe")
                    picked.remove(title.id)
                }
            }
            let saved = await library.restore(arrivals)
            for arrival in arrivals {
                let done = saved.contains(arrival.series.key)
                results[arrival.series.id] = done ? .restored : .skipped("Couldn't be saved")
                if done { picked.remove(arrival.series.id) }
            }
        }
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
