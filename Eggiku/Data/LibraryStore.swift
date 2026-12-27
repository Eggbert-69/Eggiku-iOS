import EggikuSourceAPI
import Foundation
import Observation

/// Reads and writes library files away from the main thread.
actor LibraryFiles {
    private let folder: URL

    init(folder: URL) { self.folder = folder }

    private func url(_ name: String) -> URL { folder.appending(path: name) }

    func load<Value: Decodable & Sendable>(_ type: Value.Type, _ name: String) -> Value? {
        guard let data = try? Data(contentsOf: url(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func save<Value: Encodable & Sendable>(_ value: Value, _ name: String) throws {
        let target = url(name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: target, options: .atomic)
    }

    func remove(_ name: String) { try? FileManager.default.removeItem(at: url(name)) }
}

@Observable
final class LibraryStore {
    private(set) var entries: [LibraryEntry] = []
    private(set) var news: [NewChapter] = []
    private(set) var records: [SeriesKey: SeriesRecord] = [:]
    private(set) var loaded = false
    var problem: String?

    @ObservationIgnored private let files: LibraryFiles
    @ObservationIgnored let sources: SourceRegistry

    init(folder: URL, sources: SourceRegistry) {
        files = LibraryFiles(folder: folder)
        self.sources = sources
    }

    func load() async {
        guard !loaded else { return }
        entries = await files.load([LibraryEntry].self, "library.json") ?? []
        news = await files.load([NewChapter].self, "new.json") ?? []
        if let hero { _ = await record(for: hero.series) }
        loaded = true
    }

    /// The series read most recently, shown large at the top.
    var hero: LibraryEntry? {
        entries.max { ($0.lastReadAt ?? $0.addedAt) < ($1.lastReadAt ?? $1.addedAt) }
    }

    var categories: [String] {
        let all = Set(entries.flatMap(\.categories)).subtracting(["Favorites"]).sorted()
        return ["Favorites"] + all
    }

    func entry(_ key: SeriesKey) -> LibraryEntry? { entries.first { $0.id == key } }
    func contains(_ key: SeriesKey) -> Bool { entries.contains { $0.id == key } }

    @discardableResult
    func record(for series: Series) async -> SeriesRecord {
        if let record = records[series.key] { return record }
        let record = await files.load(SeriesRecord.self, "series/\(series.key.fileName).json") ?? SeriesRecord()
        // Another call may have filled this in while the file was loading.
        if let newer = records[series.key] { return newer }
        records[series.key] = record
        return record
    }

    func add(_ series: Series) async {
        guard !contains(series.key) else { return }
        entries.append(LibraryEntry(series: series))
        await record(for: series)
        recount(series.key)
        await saveIndex()
        await saveRecord(series.key)
    }

    /// The next chapters to have ready, starting with the one being read.
    func upcoming(_ key: SeriesKey, count: Int) -> [Chapter] {
        guard let record = records[key], let next = record.next else { return [] }
        let list = record.readable
        guard let index = list.firstIndex(where: { $0.id == next.id }) else { return [] }
        return list[max(0, index - count + 1)...index].reversed()
    }

    func remove(_ key: SeriesKey) async {
        entries.removeAll { $0.id == key }
        await saveIndex()
    }

    /// Fetches the chapter list. New chapters are only announced after the first fetch.
    func refresh(_ series: Series) async throws {
        guard let source = sources.source(series.sourceID) else { throw SourceError.notFound }
        let before = await record(for: series)
        let chapters = try await source.chapters(seriesID: series.id)
        var record = records[series.key] ?? before
        let known = Set(record.chapters.map(\.id))
        let firstFetch = known.isEmpty
        record.chapters = chapters
        let now = Date.now
        for chapter in chapters where !known.contains(chapter.id) {
            record.foundAt[chapter.id] = firstFetch ? .distantPast : now
        }
        records[series.key] = record
        if !firstFetch, contains(series.key) {
            let fresh = record.readable.filter { !known.contains($0.id) }
            news.insert(contentsOf: fresh.map { NewChapter(series: series, chapter: $0, foundAt: now) }, at: 0)
            news = Array(news.prefix(300))
        }
        recount(series.key)
        await saveRecord(series.key)
        await saveIndex()
    }

    func refreshLibrary() async {
        problem = nil
        var failures = 0
        for entry in entries {
            if Task.isCancelled { return }
            do { try await refresh(entry.series) } catch is CancellationError { return } catch { failures += 1 }
        }
        if failures > 0 { problem = failures == 1 ? "1 series couldn't be checked" : "\(failures) series couldn't be checked" }
    }

    func mark(_ mark: ReadMark, chapter: Chapter, series: Series) async {
        var record = await record(for: series)
        var mark = mark
        // Reopening a finished chapter doesn't make it unread.
        if record.marks[chapter.id]?.finished == true { mark.finished = true }
        mark.updatedAt = .now
        record.marks[chapter.id] = mark
        records[series.key] = record
        if let index = entries.firstIndex(where: { $0.id == series.key }) { entries[index].lastReadAt = .now }
        recount(series.key)
        await saveRecord(series.key)
        await saveIndex()
    }

    private func recount(_ key: SeriesKey) {
        guard let index = entries.firstIndex(where: { $0.id == key }), let record = records[key] else { return }
        let list = record.readable
        entries[index].total = list.count
        entries[index].read = list.count { record.marks[$0.id]?.finished == true }
        entries[index].nextLabel = record.next?.label
    }

    private func saveIndex() async {
        do {
            try await files.save(entries, "library.json")
            try await files.save(news, "new.json")
        } catch { problem = "Your library couldn't be saved" }
    }

    private func saveRecord(_ key: SeriesKey) async {
        guard let record = records[key] else { return }
        do { try await files.save(record, "series/\(key.fileName).json") } catch { problem = "Your progress couldn't be saved" }
    }
}

#if DEBUG
extension LibraryStore {
    func fillDemo() {
        let day = 86_400.0
        for index in DemoSource.titles.indices {
            let series = DemoSource.series(index)
            var record = SeriesRecord(chapters: DemoSource.chapters(index))
            for number in 1...DemoSource.read[index] {
                record.marks["s\(index)-c\(number)"] = ReadMark(
                    page: 11, offset: 1, pageCount: 12, finished: true,
                    updatedAt: Date.now.addingTimeInterval(-Double(DemoSource.read[index] - number) * day / 3 - Double(index) * 3600))
            }
            records[series.key] = record
            entries.append(LibraryEntry(
                series: series, lastReadAt: .now.addingTimeInterval(-Double(index) * 3600),
                total: DemoSource.counts[index], read: DemoSource.read[index], nextLabel: record.next?.label))
        }
        news = [1, 5, 3, 7, 2, 4, 9, 10].enumerated().map { place, index in
            NewChapter(series: DemoSource.series(index), chapter: DemoSource.chapters(index)[0],
                       foundAt: Calendar.current.startOfDay(for: .now).addingTimeInterval(place < 4 ? 60 : -day / 2))
        }
    }
}
#endif
