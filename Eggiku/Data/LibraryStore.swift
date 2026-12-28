import EggikuFiles
import EggikuSourceAPI
import Foundation
import Observation

@Observable
final class LibraryStore {
    private(set) var entries: [LibraryEntry] = []
    private(set) var news: [NewChapter] = []
    /// One line per series, newest first. Clearing it never touches your progress.
    private(set) var history: [HistoryItem] = []
    private(set) var records: [SeriesKey: SeriesRecord] = [:]
    /// The order you put your categories in. It also keeps ones with nothing in them yet.
    private(set) var categoryOrder: [String] = []
    /// What you read each day, by date.
    private(set) var reading: [String: ReadingDay] = [:]
    private(set) var loaded = false
    var problem: String?
    /// Something about your saved data that you should know straight away.
    var warning: String?
    /// Called after new reading progress is safely saved.
    @ObservationIgnored var onProgress: ((SeriesKey) -> Void)?

    @ObservationIgnored private let files: SafeFiles
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    /// Series still waiting for their first chapter list, such as after a big restore.
    private(set) var awaitingChapters = 0
    @ObservationIgnored private var isFilling = false
    @ObservationIgnored private var refreshing: [SeriesKey: Task<Void, any Error>] = [:]
    @ObservationIgnored private var tried: Set<SeriesKey> = []
    @ObservationIgnored let sources: SourceRegistry

    init(folder: URL, sources: SourceRegistry) {
        files = SafeFiles(folder: folder)
        self.sources = sources
    }

    func load() async {
        guard !loaded else { return }
        if let loading { return await loading.value }
        let task = Task {
            entries = await open([LibraryEntry].self, "library.json") ?? []
            news = await open([NewChapter].self, "new.json") ?? []
            categoryOrder = await open([String].self, "categories.json") ?? []
            reading = await open([String: ReadingDay].self, "reading.json") ?? [:]
            if let hero { _ = await record(for: hero.series) }
            if let saved = await open([HistoryItem].self, "history.json") { history = saved } else { await startHistory() }
            loaded = true
        }
        loading = task
        await task.value
    }

    /// The first time, history starts with what your library already knows.
    private func startHistory() async {
        for entry in entries where entry.lastReadAt != nil {
            let record = await record(for: entry.series)
            let last = record.marks.filter { $0.value.byHand != true && $0.value.isStarted }.max { $0.value.updatedAt < $1.value.updatedAt }
            guard let last, let chapter = record.chapters.first(where: { $0.id == last.key }) else { continue }
            history.append(HistoryItem(series: entry.series, chapter: chapter, mark: last.value))
        }
        history.sort { $0.readAt > $1.readAt }
        if !history.isEmpty { await saveHistory() }
    }

    private func remember(_ item: HistoryItem) async {
        if let old = history.first(where: { $0.id == item.id }), old.readAt > item.readAt { return }
        history.removeAll { $0.id == item.id }
        history.insert(item, at: 0)
        history = Array(history.prefix(300))
        await saveHistory()
    }

    func forget(_ key: SeriesKey) async {
        history.removeAll { $0.id == key }
        await saveHistory()
    }

    func clearHistory() async {
        history = []
        await saveHistory()
    }

    /// The chapter to open from a line of history: the same one, or the one after it once it's finished.
    func continuing(_ item: HistoryItem) -> Chapter? {
        guard item.finished else { return item.chapter }
        guard let list = records[item.id]?.readable, let index = list.firstIndex(where: { $0.id == item.chapter.id }), index > 0 else { return nil }
        return list[index - 1]
    }

    @discardableResult
    private func saveHistory() async -> Bool {
        revision += 1
        let (history, revision) = (history, revision)
        do {
            try await files.save(history, "history.json", revision: revision)
            return true
        } catch {
            problem = "Your history couldn't be saved"
            return false
        }
    }

    /// A file that can't be read is left exactly as it is, and nothing is saved over it.
    private func open<Value: Decodable & Sendable>(_ type: Value.Type, _ name: String) async -> Value? {
        do { return try await files.load(type, name) } catch {
            problem = "Some saved data couldn't be read. It has been kept as it was, and nothing will be saved over it."
            warning = problem
            return nil
        }
    }

    /// The series read most recently, shown large at the top.
    var hero: LibraryEntry? {
        entries.max { ($0.lastReadAt ?? $0.addedAt) < ($1.lastReadAt ?? $1.addedAt) }
    }

    var categories: [String] {
        let kept = categoryOrder.contains(Self.favorites) ? categoryOrder : [Self.favorites] + categoryOrder
        return kept + Set(entries.flatMap(\.categories)).subtracting(kept).sorted()
    }

    /// Where a series goes when it isn't in anything else, so it can't be renamed or deleted.
    static let favorites = "Favorites"

    func entry(_ key: SeriesKey) -> LibraryEntry? { entries.first { $0.id == key } }
    func contains(_ key: SeriesKey) -> Bool { entries.contains { $0.id == key } }

    @discardableResult
    func record(for series: Series) async -> SeriesRecord {
        if let record = records[series.key] { return record }
        let record = await open(SeriesRecord.self, "series/\(series.key.fileName).json") ?? SeriesRecord()
        // Another call may have filled this in while the file was loading.
        if let newer = records[series.key] { return newer }
        records[series.key] = record
        return record
    }

    func add(_ series: Series) async {
        await load()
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

    func remove(_ key: SeriesKey) async { await remove([key]) }

    func remove(_ keys: Set<SeriesKey>) async {
        await load()
        entries.removeAll { keys.contains($0.id) }
        news.removeAll { keys.contains($0.series.key) }
        await saveIndex()
    }

    /// Fetches the chapter list. New chapters are only announced after the first fetch.
    func refresh(_ series: Series) async throws {
        // Two refreshes of one series share a request, so an older answer can't replace a newer one.
        if let running = refreshing[series.key] { return try await running.value }
        let task = Task { try await fetchChapters(series) }
        refreshing[series.key] = task
        defer { refreshing[series.key] = nil }
        try await task.value
    }

    private func fetchChapters(_ series: Series) async throws {
        await load()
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
        // One restored from a backup only knew the chapter by name until now.
        if let index = history.firstIndex(where: { $0.id == series.key }), let chapter = chapters.first(where: { $0.id == history[index].chapter.id }), chapter != history[index].chapter {
            history[index].chapter = chapter
            await saveHistory()
        }
        if !firstFetch, contains(series.key) {
            let listed = Set(news.map(\.id))
            let fresh = record.readable.filter { !known.contains($0.id) && !listed.contains("\(series.sourceID)/\($0.id)") }
            news.insert(contentsOf: fresh.map { NewChapter(series: series, chapter: $0, foundAt: now) }, at: 0)
            news = Array(news.prefix(300))
        }
        recount(series.key)
        await saveRecord(series.key)
        await saveIndex()
    }

    /// Checks everything, or just one category.
    func refreshLibrary(in category: String? = nil) async {
        problem = nil
        var failures = 0
        for entry in entries where category == nil || entry.categories.contains(category!) {
            if Task.isCancelled { return }
            do { try await refresh(entry.series) } catch is CancellationError { return } catch { failures += 1 }
        }
        if failures > 0 { problem = failures == 1 ? "1 series couldn't be checked" : "\(failures) series couldn't be checked" }
    }

    /// Series brought over from a backup can arrive before their chapters do. Each is tried once each time the app is opened, most recently read first.
    func fetchMissing() async {
        guard !isFilling else { return }
        isFilling = true
        defer { isFilling = false; awaitingChapters = 0 }
        while !Task.isCancelled {
            let missing = entries.filter { $0.total == 0 && !tried.contains($0.id) }
            guard let entry = missing.max(by: { ($0.lastReadAt ?? $0.addedAt) < ($1.lastReadAt ?? $1.addedAt) }) else { return }
            awaitingChapters = missing.count
            tried.insert(entry.id)
            do { try await refresh(entry.series) } catch SourceError.offline, SourceError.rateLimited(_), is CancellationError {
                tried.remove(entry.id)
                return
            } catch {}
        }
    }

    /// Looks for new chapters when you open the app, at most every six hours.
    func refreshIfOld(_ defaults: UserDefaults = .standard) async {
        let last = defaults.object(forKey: "library.checked") as? Date ?? .distantPast
        guard loaded, !entries.isEmpty, last.timeIntervalSinceNow < -6 * 3600 else { return }
        defaults.set(Date.now, forKey: "library.checked")
        await refreshLibrary()
    }

    /// Checks as many series as iOS leaves time for, starting with those checked longest ago.
    func checkInBackground(_ defaults: UserDefaults = .standard, seconds: Double = 18) async -> [NewChapter] {
        await load()
        let end = Date.now.addingTimeInterval(seconds)
        let before = Set(news.map(\.id))
        var checked = defaults.dictionary(forKey: "library.checkedEach") as? [String: Date] ?? [:]
        let order = entries.sorted { checked[$0.id.fileName] ?? .distantPast < checked[$1.id.fileName] ?? .distantPast }
        for entry in order {
            if Task.isCancelled || Date.now > end { break }
            do { try await refresh(entry.series) } catch SourceError.offline { break } catch is CancellationError { break } catch {}
            // One that keeps failing waits its turn too, so it can't hold up the rest.
            checked[entry.id.fileName] = .now
        }
        defaults.set(checked.filter { name, _ in entries.contains { $0.id.fileName == name } }, forKey: "library.checkedEach")
        return news.filter { !before.contains($0.id) }
    }

    /// Returns false if it couldn't be saved, so the reader can try again.
    func mark(_ mark: ReadMark, chapter: Chapter, series: Series) async -> Bool {
        await load()
        var record = await record(for: series)
        var mark = mark
        // Marks carry the time you were on the page, so a late save can't undo a newer one.
        if let old = record.marks[chapter.id], old.updatedAt > mark.updatedAt { return true }
        let finishes = mark.finished && mark.byHand != true && record.marks[chapter.id]?.finished != true
        // Reopening a finished chapter doesn't make it unread.
        if record.marks[chapter.id]?.finished == true { mark.finished = true }
        record.marks[chapter.id] = mark
        records[series.key] = record
        if let index = entries.firstIndex(where: { $0.id == series.key }) { entries[index].lastReadAt = .now }
        recount(series.key)
        let saved = await saveRecord(series.key)
        await saveIndex()
        await remember(HistoryItem(series: series, chapter: chapter, mark: mark))
        if finishes { await log { $0.chapters += 1 } }
        if saved { onProgress?(series.key) }
        return saved
    }

    /// Adds time spent reading a chapter.
    func addTime(_ seconds: Double, chapter: Chapter, series: Series) async {
        guard seconds >= 1 else { return }
        await load()
        var record = await record(for: series)
        record.times = (record.times ?? [:]).merging([chapter.id: seconds], uniquingKeysWith: +)
        records[series.key] = record
        recount(series.key)
        await saveRecord(series.key)
        if contains(series.key) { await saveIndex() }
        await log { $0.seconds += seconds }
    }

    /// Takes chapter times from another phone. Each keeps whichever is longer, so nothing is counted twice.
    func takeTimes(_ times: [String: Double], key: SeriesKey) async {
        guard var record = records[key] else { return }
        let merged = (record.times ?? [:]).merging(times, uniquingKeysWith: max)
        guard !times.isEmpty, merged != record.times else { return }
        record.times = merged
        records[key] = record
        recount(key)
        await saveRecord(key)
        await saveIndex()
    }

    private func log(_ change: (inout ReadingDay) -> Void) async {
        change(&reading[ReadingDay.name(), default: ReadingDay()])
        await saveReading()
    }

    @discardableResult
    private func saveReading() async -> Bool {
        revision += 1
        let (reading, revision) = (reading, revision)
        do {
            try await files.save(reading, "reading.json", revision: revision)
            return true
        } catch {
            problem = "Your reading time couldn't be saved"
            return false
        }
    }

    /// Marks chapters read or unread because you asked. Nothing else about the series changes.
    func setRead(_ read: Bool, _ chapters: [Chapter], series: Series) async {
        await load()
        var record = await record(for: series)
        let now = Date.now
        // Newest first, so each gets a slightly earlier time and the right chapter comes up next.
        for (index, chapter) in chapters.enumerated() {
            let old = record.marks[chapter.id]
            guard read ? old?.finished != true : old != nil else { continue }
            record.marks[chapter.id] = ReadMark(pageCount: old?.pageCount ?? chapter.pageCount, finished: read, updatedAt: now.addingTimeInterval(-Double(index) / 1000), byHand: true)
        }
        records[series.key] = record
        recount(series.key)
        let saved = await saveRecord(series.key)
        await saveIndex()
        if saved { onProgress?(series.key) }
    }

    /// A series always stays in at least one category, so it can't disappear from view.
    func setCategory(_ name: String, _ on: Bool, key: SeriesKey) async { await setCategory(name, on, keys: [key]) }

    func setCategory(_ name: String, _ on: Bool, keys: Set<SeriesKey>) async {
        await load()
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = categories
        // "weekend" goes in "Weekend" rather than making a second one.
        guard let name = all.first(where: { $0 == typed }) ?? all.first(where: { $0.caseInsensitiveCompare(typed) == .orderedSame }) ?? freeName(typed) else { return }
        if on, !all.contains(name) { await arrangeCategories(all + [name]) }
        for index in entries.indices where keys.contains(entries[index].id) {
            entries[index].categories.removeAll { $0 == name }
            if on { entries[index].categories.append(name) }
            if entries[index].categories.isEmpty { entries[index].categories = [Self.favorites] }
        }
        await saveIndex()
    }

    /// The name tidied up, or nil if it's empty or already taken.
    func freeName(_ text: String, replacing old: String? = nil) -> String? {
        let name = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
        guard !name.isEmpty, name.caseInsensitiveCompare("All") != .orderedSame,
              !categories.contains(where: { $0 != old && $0.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        return name
    }

    /// Makes an empty category.
    func addCategory(_ text: String) async {
        await load()
        guard let name = freeName(text) else { return }
        await arrangeCategories(categories + [name])
    }

    func renameCategory(_ old: String, to text: String) async {
        await load()
        guard old != Self.favorites, categories.contains(old), let name = freeName(text, replacing: old), name != old else { return }
        let order = categories.map { $0 == old ? name : $0 }
        for index in entries.indices { entries[index].categories = entries[index].categories.map { $0 == old ? name : $0 } }
        await arrangeCategories(order)
        await saveIndex()
    }

    /// Series that were only in this category go to Favorites. Nothing leaves your library.
    func deleteCategory(_ name: String) async {
        await load()
        guard name != Self.favorites else { return }
        let order = categories.filter { $0 != name }
        for index in entries.indices where entries[index].categories.contains(name) {
            entries[index].categories.removeAll { $0 == name }
            if entries[index].categories.isEmpty { entries[index].categories = [Self.favorites] }
        }
        await arrangeCategories(order)
        await saveIndex()
    }

    func arrangeCategories(_ names: [String]) async {
        categoryOrder = names
        revision += 1
        let revision = revision
        do { try await files.save(names, "categories.json", revision: revision) } catch {
            problem = "Your categories couldn't be saved"
            warning = problem
        }
    }

    /// Adds categories from a backup, in its order, after any you've arranged here.
    func bringCategories(_ names: [String]) async {
        await load()
        let order = categoryOrder + names.filter { !categoryOrder.contains($0) }
        if order != categoryOrder { await arrangeCategories(order) }
    }

    /// Series in Favorites that are also in another category.
    var sortedFavorites: Set<SeriesKey> {
        Set(entries.filter { $0.categories.contains(Self.favorites) && $0.categories.count > 1 }.map(\.id))
    }

    /// Adds a series from a backup. What's already here is kept unless the backup is newer, and finished stays finished.
    func restore(_ arrivals: [Arrival]) async -> Set<SeriesKey> {
        await load()
        var saved = Set<SeriesKey>()
        for arrival in arrivals {
            let key = arrival.series.key
            var record = await record(for: arrival.series)
            if record.chapters.isEmpty { record.chapters = arrival.chapters }
            if !arrival.times.isEmpty { record.times = (record.times ?? [:]).merging(arrival.times, uniquingKeysWith: max) }
            for (id, mark) in arrival.marks {
                if let old = record.marks[id], old.finished || old.updatedAt >= mark.updatedAt { continue }
                record.marks[id] = mark
            }
            records[key] = record
            // A new arrival goes where it was before, and in Favorites only if it wasn't in anything.
            if !contains(key) { entries.append(LibraryEntry(series: arrival.series, categories: arrival.categories.isEmpty ? [Self.favorites] : [])) }
            if let index = entries.firstIndex(where: { $0.id == key }) {
                for name in arrival.categories where !entries[index].categories.contains(name) { entries[index].categories.append(name) }
                if let lastRead = arrival.lastRead { entries[index].lastReadAt = max(entries[index].lastReadAt ?? .distantPast, lastRead) }
            }
            recount(key)
            if await saveRecord(key) { saved.insert(key) }
        }
        guard await saveIndex() else { return [] }
        let visits = arrivals.compactMap { arrival -> HistoryItem? in
            guard saved.contains(arrival.series.key), var item = arrival.history else { return nil }
            if let chapter = records[item.id]?.chapters.first(where: { $0.id == item.chapter.id }) { item.chapter = chapter }
            return item
        }
        if !visits.isEmpty {
            mergeHistory(visits)
            await saveHistory()
        }
        return saved
    }

    /// One series from an Android backup.
    struct Arrival {
        var series: Series
        var marks: [String: ReadMark]
        var categories: [String]
        var lastRead: Date?
        var chapters: [Chapter] = []
        /// The last chapter you opened.
        var history: HistoryItem?
        /// Seconds spent on each chapter.
        var times: [String: Double] = [:]
    }

    /// Everything needed to rebuild the library. Stops if any of it can't be read, rather than leaving something out.
    func makeBackup() async throws -> LibraryBackup {
        await load()
        do {
            _ = try await files.load([LibraryEntry].self, "library.json")
            _ = try await files.load([NewChapter].self, "new.json")
            _ = try await files.load([String].self, "categories.json")
            _ = try await files.load([String: ReadingDay].self, "reading.json")
            var items: [LibraryBackup.Item] = []
            for entry in entries {
                let saved = try await files.load(SeriesRecord.self, "series/\(entry.id.fileName).json")
                items.append(LibraryBackup.Item(entry: entry, record: records[entry.id] ?? saved ?? SeriesRecord()))
            }
            return LibraryBackup(items: items, news: news, history: history, categories: categories, reading: reading)
        } catch { throw LibraryBackup.Failure.damagedLibrary }
    }

    /// Adds a backup of this app to what's here. Newer progress wins, finished stays finished, and nothing is removed.
    func restore(_ backup: LibraryBackup) async -> Bool {
        await load()
        var saved = true
        for item in backup.items {
            let key = item.entry.id
            var record = await record(for: item.entry.series)
            if record.chapters.isEmpty { record.chapters = item.record.chapters }
            record.foundAt.merge(item.record.foundAt) { here, _ in here }
            if let times = item.record.times { record.times = (record.times ?? [:]).merging(times, uniquingKeysWith: max) }
            for (id, mark) in item.record.marks {
                if let old = record.marks[id], old.finished || old.updatedAt >= mark.updatedAt { continue }
                record.marks[id] = mark
            }
            records[key] = record
            if let index = entries.firstIndex(where: { $0.id == key }) {
                for name in item.entry.categories where !entries[index].categories.contains(name) { entries[index].categories.append(name) }
                if let last = item.entry.lastReadAt { entries[index].lastReadAt = max(entries[index].lastReadAt ?? .distantPast, last) }
            } else {
                var entry = item.entry
                if entry.categories.isEmpty { entry.categories = [Self.favorites] }
                entries.append(entry)
            }
            recount(key)
            saved = await saveRecord(key) && saved
        }
        let listed = Set(news.map(\.id))
        news = Array((news + backup.news.filter { !listed.contains($0.id) }).sorted { $0.foundAt > $1.foundAt }.prefix(300))
        mergeHistory(backup.history ?? [])
        if let days = backup.reading {
            reading.merge(days) { ReadingDay(seconds: max($0.seconds, $1.seconds), chapters: max($0.chapters, $1.chapters)) }
            saved = await saveReading() && saved
        }
        saved = await saveHistory() && saved
        await bringCategories(backup.categories ?? [])
        return await saveIndex() && saved
    }

    /// One line per series, keeping whichever visit is newer.
    private func mergeHistory(_ visits: [HistoryItem]) {
        for item in visits {
            if let old = history.first(where: { $0.id == item.id }), old.readAt >= item.readAt { continue }
            history.removeAll { $0.id == item.id }
            history.append(item)
        }
        history = Array(history.sorted { $0.readAt > $1.readAt }.prefix(300))
    }

    /// Takes newer progress from another device. A chapter you've read since `before` is left alone.
    func take(_ marks: [String: ReadMark], over before: [String: ReadMark], key: SeriesKey) async -> Set<String> {
        guard var record = records[key] else { return [] }
        var taken: Set<String> = []
        for (id, mark) in marks where record.marks[id] == before[id] {
            record.marks[id] = mark
            taken.insert(id)
        }
        guard !taken.isEmpty else { return [] }
        records[key] = record
        if let index = entries.firstIndex(where: { $0.id == key }), let latest = taken.compactMap({ marks[$0]?.updatedAt }).max() {
            entries[index].lastReadAt = max(entries[index].lastReadAt ?? .distantPast, latest)
        }
        recount(key)
        guard await saveRecord(key) else { return [] }
        await saveIndex()
        return taken
    }

    private func recount(_ key: SeriesKey) {
        guard let index = entries.firstIndex(where: { $0.id == key }), let record = records[key] else { return }
        let list = record.readable
        entries[index].total = list.count
        entries[index].read = list.count { record.marks[$0.id]?.finished == true }
        entries[index].nextLabel = record.next?.label
        if let times = record.times {
            let spent = SeriesTime(times.filter { record.marks[$0.key]?.finished == true })
            entries[index].seconds = SeriesTime(times).total
            entries[index].pace = spent.chapters >= 5 ? spent.average.map { min(3600, max(30, $0)) } : nil
        }
    }

    @discardableResult
    private func saveIndex() async -> Bool {
        do {
            revision += 1
            let (entries, news, revision) = (entries, news, revision)
            try await files.save(entries, "library.json", revision: revision)
            try await files.save(news, "new.json", revision: revision)
            return true
        } catch {
            problem = "Your library couldn't be saved"
            warning = problem
            return false
        }
    }

    @discardableResult
    private func saveRecord(_ key: SeriesKey) async -> Bool {
        guard let record = records[key] else { return true }
        revision += 1
        do {
            try await files.save(record, "series/\(key.fileName).json", revision: revision)
            return true
        } catch {
            problem = "Your progress couldn't be saved"
            warning = problem
            return false
        }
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
            record.times = Dictionary(uniqueKeysWithValues: record.marks.keys.map { ($0, 250.0 + Double(index) * 20) })
            records[series.key] = record
            entries.append(LibraryEntry(
                series: series, categories: [["Favorites"], ["Up next"], ["Weekend", "Favorites"]][index % 3], lastReadAt: .now.addingTimeInterval(-Double(index) * 3600),
                total: DemoSource.counts[index], read: DemoSource.read[index], nextLabel: record.next?.label))
            recount(series.key)
        }
        for back in 0..<9 { reading[ReadingDay.name(.now.addingTimeInterval(-Double(back) * day))] = ReadingDay(seconds: Double(1500 + back * 240), chapters: 5 + back % 3) }
        categoryOrder = ["Favorites", "Up next", "Weekend", "Finished"]
        history = [0, 5, 2, 3, 7, 1, 9].enumerated().map { place, index in
            let read = DemoSource.read[index], chapters = DemoSource.chapters(index)
            let finished = [2, 3, 1].contains(index)
            let time = place < 3 ? Date.now.addingTimeInterval(-Double(place) - 1) : Calendar.current.startOfDay(for: .now).addingTimeInterval(-3600 * Double(place))
            return HistoryItem(series: DemoSource.series(index), chapter: chapters[DemoSource.counts[index] - read - (finished ? 0 : 1)],
                               mark: ReadMark(page: finished ? 11 : 3 + place, pageCount: 12, finished: finished, updatedAt: time))
        }
        news = [1, 5, 3, 7, 2, 4, 9, 10].enumerated().map { place, index in
            NewChapter(series: DemoSource.series(index), chapter: DemoSource.chapters(index)[0],
                       foundAt: Calendar.current.startOfDay(for: .now).addingTimeInterval(place < 4 ? 60 : -day / 2))
        }
    }
}
#endif
