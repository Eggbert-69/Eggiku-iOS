import EggikuBackup
import EggikuFiles
import EggikuSourceAPI
import Foundation
import Observation

/// Brings series over from an Eggiku for Android backup. Nothing happens until you tap Restore, and the file is only read.
@Observable
final class BackupRestore {
    enum Result: Equatable { case waiting, working, restored, needsReview, skipped(String) }

    private(set) var choices: BackupChoices?
    private(set) var results: [String: Result] = [:]
    private(set) var isReading = false
    private(set) var isRestoring = false
    private(set) var problem: String?
    /// Starts with everything that matched.
    private(set) var picked: Set<String> = []

    private(set) var unrated: Set<String> = []
    private(set) var excluded: Set<String> = []

    private var blockedOneManga: Set<String> = []

    var backupOnlyIDs: Set<String> {
        blockedOneManga.intersection(picked).subtracting(excluded)
    }

    /// Only the separate warning can authorize this import. No URLs from the file are opened.
    func importBackupOnly(_ approved: Set<String>, into library: LibraryStore) async {
        guard !isReading, !isRestoring, let choices, !approved.isEmpty, approved == backupOnlyIDs else { return }
        let titles = choices.titles.filter { $0.catalog == .oneManga && approved.contains($0.id) }
        guard titles.count == approved.count else { return }
        isRestoring = true
        defer { isRestoring = false }
        let arrivals = titles.map { title in
            results[title.id] = .working
            let series = Series(id: title.seriesID, sourceID: title.catalog.sourceID, title: title.title,
                                rating: .suggestive, layout: .strip)
            return LibraryStore.Arrival(series: series, marks: Self.marks(title), categories: title.categories,
                                        lastRead: title.history.values.max())
        }
        let saved = await library.restore(arrivals)
        // Newly added backup-only entries were absent during the live restore.
        await bringReading(choices, into: library, limitedTo: saved)
        for (title, arrival) in zip(titles, arrivals) {
            finish(title.id, saved.contains(arrival.series.key))
        }
    }

    func canSelectAll(_ id: String) -> Bool {
        results[id] != .restored && !unrated.contains(id) && !excluded.contains(id)
    }

    var pendingUnrated: Set<String> {
        unrated.subtracting(picked).subtracting(excluded)
    }

    func confirmAllUnrated() {
        guard !isRestoring, !isReading else { return }
        picked.formUnion(pendingUnrated)
    }

    func confirmUnrated(_ id: String) {
        guard !isRestoring, !isReading, unrated.contains(id), !excluded.contains(id), results[id] != .restored else { return }
        picked.insert(id)
    }

    var restoredCount: Int { results.values.count { $0 == .restored } }

    func pick(_ ids: [String], _ on: Bool) {
        for id in ids where results[id] != .restored {
            if !on { picked.remove(id) } else if canSelectAll(id) { picked.insert(id) }
        }
    }

    func open(_ url: URL) async {
        guard !isRestoring, !isReading else { return }
        blockedOneManga = []
        isReading = true
        choices = nil
        unrated = []
        excluded = []
        picked = []
        results = [:]
        problem = nil
        broughtCount = nil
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
        guard !isRestoring, let choices else { return }
        isRestoring = true
        defer { isRestoring = false }
        await library.bringCategories(choices.categories)
        let titles = choices.titles.filter { picked.contains($0.id) && results[$0.id] != .restored }
        for title in titles {
            blockedOneManga.remove(title.id)
            results[title.id] = .waiting
        }
        for catalog in AndroidCatalog.allCases {
            let batch = titles.filter { $0.catalog == catalog }
            guard !batch.isEmpty else { continue }
            guard let source = library.sources.source(catalog.sourceID) else {
                for title in batch { results[title.id] = .skipped("Source unavailable") }
                continue
            }
            if catalog == .mangaDex {
                await restoreDex(batch, from: source, into: library)
            } else if let direct = source as? DirectSource {
                await restoreDirect(batch, from: direct, into: library)
            } else {
                for title in batch { results[title.id] = .skipped("Source unavailable") }
            }
        }
        await bringReading(choices, into: library)
    }

    /// How many series the last "reading times only" changed.
    private(set) var broughtCount: Int?

    /// Adds only times, dates and stars, for series that are already on this phone. Nothing is downloaded or added to the library.
    func bringReadingOnly(into library: LibraryStore) async {
        guard !isRestoring, let choices else { return }
        isRestoring = true
        defer { isRestoring = false }
        broughtCount = await bringReading(choices, into: library)
    }

    @discardableResult
    private func bringReading(_ choices: BackupChoices, into library: LibraryStore, limitedTo saved: Set<SeriesKey>? = nil) async -> Int {
        var count = 0
        for title in choices.timed {
            let key = SeriesKey(sourceID: title.catalog.sourceID, seriesID: title.seriesID)
            if let saved, !saved.contains(key) { continue }
            let id = { title.catalog.chapterID($0, seriesID: title.seriesID) }
            let sessions = ReadSession.fromAndroid(title.durations, chapters: title.chapters, history: title.history, id: id)
            var visit: (chapter: Chapter, at: Date)?
            for (url, date) in title.history where date.timeIntervalSince1970 > 0 && date > visit?.at ?? .distantPast {
                guard let chapterID = id(url) else { continue }
                let details = title.chapters.first { $0.url == url }
                visit = (Chapter(id: chapterID, seriesID: title.seriesID, number: details?.number, title: details?.name), date)
            }
            if await library.bring(sessions, lastVisit: visit, rating: title.rating, to: key) { count += 1 }
        }
        return count
    }

    private func restoreDex(_ titles: [BackupChoices.Title], from source: any ComicSource, into library: LibraryStore) async {
        for start in stride(from: 0, to: titles.count, by: 100) {
            let group = titles[start..<min(start + 100, titles.count)]
            for title in group { results[title.id] = .working }
            let found: [String: Series]
            do { found = Dictionary(try await source.series(ids: group.map(\.seriesID)).map { ($0.id, $0) }) { first, _ in first } } catch {
                for title in titles[start...] { results[title.id] = .skipped(error.plainMessage) }
                return
            }
            var arrivals: [LibraryStore.Arrival] = []
            for title in group {
                if let series = found[title.seriesID], SafeSeries.isSafe(series) {
                    arrivals.append(LibraryStore.Arrival(series: series, marks: Self.marks(title), categories: title.categories, lastRead: title.history.values.max()))
                } else {
                    results[title.id] = .skipped(found[title.seriesID] == nil ? "No longer on MangaDex" : "Not confirmed safe")
                    picked.remove(title.id)
                }
            }
            let saved = await library.restore(arrivals)
            for arrival in arrivals {
                finish(arrival.series.id, saved.contains(arrival.series.key))
            }
        }
    }

    private func finish(_ id: String, _ saved: Bool) {
        results[id] = saved ? .restored : .skipped("Couldn't be saved")
        if saved { picked.remove(id); unrated.remove(id); blockedOneManga.remove(id) }
    }

    private func restoreDirect(_ titles: [BackupChoices.Title], from source: DirectSource, into library: LibraryStore) async {
        for (index, title) in titles.enumerated() {
            results[title.id] = .working
            do {
                try Task.checkCancellation()
                guard let series = try await source.restoreSeries(title, allowUnrated: unrated.contains(title.id) && picked.contains(title.id))
                else { throw RestoreCheck.adult }
                // Old Atsumaru used the series slug and chapter number instead of stable chapter IDs.
                var chapters: [Chapter] = []
                if title.legacySlug != nil && title.chapters.contains(where: \.hasProgress) {
                    chapters = try await source.chapters(seriesID: series.id)
                }
                let arrival = LibraryStore.Arrival(series: series, marks: Self.marks(title, chapters: chapters),
                                                   categories: title.categories, lastRead: title.history.values.max(),
                                                   chapters: chapters)
                let saved = await library.restore([arrival])
                finish(title.id, saved.contains(series.key))
            } catch RestoreCheck.unrated {
                picked.remove(title.id)
                unrated.insert(title.id)
                results[title.id] = .needsReview
            } catch RestoreCheck.adult {
                picked.remove(title.id)
                unrated.remove(title.id)
                excluded.insert(title.id)
                results[title.id] = .skipped("Adult or restricted")
            } catch {
                results[title.id] = .skipped(error.plainMessage)
                if let failure = error as? SourceError, failure == .notFound {
                    picked.remove(title.id)
                    unrated.remove(title.id)
                    continue
                }
                if let failure = error as? SourceError, failure == .blocked, title.catalog == .oneManga {
                    // The site refused the batch. Do not retry every remaining request.
                    for pending in titles[index...] {
                        results[pending.id] = .skipped("1Manga.co refused the live check")
                        if source.valid(pending.seriesID) && !pending.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            blockedOneManga.insert(pending.id)
                        }
                    }
                    return
                }
                // One blocked catalog must not prevent other sources from restoring.
                if let failure = error as? SourceError, failure == .badResponse { continue }
                for remaining in titles.dropFirst(index + 1) { results[remaining.id] = .skipped("Try this source again later") }
                return
            }
        }
    }

    static func marks(_ title: BackupChoices.Title, chapters: [Chapter] = []) -> [String: ReadMark] {
        let numbers = Dictionary(grouping: chapters.filter { $0.seriesID == title.seriesID }, by: { $0.number ?? "" })
        var marks: [String: ReadMark] = [:]
        for chapter in title.chapters where chapter.hasProgress {
            let id: String
            if let exact = title.catalog.chapterID(chapter.url, seriesID: title.seriesID) {
                id = exact
            } else if let slug = title.legacySlug {
                let parts = chapter.url.split(separator: "/")
                guard parts.count == 2, String(parts[0]) == slug,
                      let matches = numbers[String(parts[1])], matches.count == 1,
                      let match = matches.first else { continue }
                id = match.id
            } else { continue }
            let read = min(.now, max(Date(timeIntervalSince1970: 0), title.history[chapter.url] ?? chapter.changedAt))
            if let old = marks[id], old.finished || (!chapter.read && old.updatedAt >= read) { continue }
            marks[id] = ReadMark(page: chapter.read ? 0 : chapter.lastPageRead, finished: chapter.read, updatedAt: read)
        }
        return marks
    }
}
