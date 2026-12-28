import EggikuBackup
import EggikuSourceAPI
import Foundation

/// One sitting with one chapter. Reading it again adds another, and never replaces this one.
nonisolated struct ReadSession: Codable, Hashable, Identifiable, Sendable {
    var id = UUID().uuidString
    var chapter: String
    var number: String?
    var title: String?
    var start: Date
    var seconds = 0.0

    /// Shorter than this and you were only looking, so it isn't part of the log.
    static let shortest = 30.0
    /// Longer than this and you probably fell asleep. It counts in the total, but not in averages.
    static let asleep = 2.0 * 3600

    private static let android = "android:"
    /// Android keeps one total for each chapter, so there's only ever one of these per chapter.
    static func fromAndroid(_ chapter: String, number: String?, title: String?, start: Date, seconds: Double) -> ReadSession {
        ReadSession(id: android + chapter, chapter: chapter, number: number, title: title, start: start, seconds: seconds)
    }

    /// The times in an Android backup or sync, one for each chapter whose address can be matched.
    static func fromAndroid(_ durations: [String: Double], chapters: [AndroidChapter], history: [String: Date], id: (String) -> String?) -> [ReadSession] {
        let known = Dictionary(chapters.map { ($0.url, $0) }) { first, _ in first }
        var found: [String: ReadSession] = [:]
        for (url, seconds) in durations {
            guard let chapter = id(url) else { continue }
            let details = known[url]
            guard let date = history[url] ?? details?.changedAt, date.timeIntervalSince1970 > 0 else { continue }
            let session = fromAndroid(chapter, number: details?.number, title: details?.name, start: min(date, .now), seconds: seconds)
            found[chapter] = found[chapter]?.joined(session) ?? session
        }
        return Array(found.values)
    }

    /// The same session from two places. The longer one wins, so bringing it in twice adds nothing.
    func joined(_ other: ReadSession) -> ReadSession {
        var result = self
        result.seconds = max(seconds, other.seconds)
        if id.hasPrefix(Self.android) { result.start = max(start, other.start) }
        result.number = number ?? other.number
        result.title = title ?? other.title
        return result
    }
}

/// Which series have a log, and since when this app has kept one.
nonisolated struct ReadingIndex: Codable, Sendable {
    var began = Date.now
    var series: Set<SeriesKey> = []
}

/// Counts time only while you're really reading. After a while with nothing touched it stops, and carries on at the next touch.
nonisolated struct ReadClock: Sendable {
    /// Seconds without a touch before it stops. Nil never stops.
    var idle: Double? = 300
    private var counted = 0.0
    private var started: Date?
    private var active = Date.distantPast

    init(idle: Double? = 300) { self.idle = idle }

    var isRunning: Bool { started != nil }

    mutating func start(_ now: Date = .now) { (counted, started, active) = (0, now, now) }

    private func end(_ now: Date) -> Date { idle.map { min(now, active.addingTimeInterval($0)) } ?? now }

    /// You touched something, or the page moved.
    mutating func ping(_ now: Date = .now) {
        guard let started else { return }
        let end = end(now)
        if end < now {
            counted += max(0, end.timeIntervalSince(started))
            self.started = now
        }
        active = now
    }

    /// The seconds so far, without stopping.
    func seconds(_ now: Date = .now) -> Double {
        guard let started else { return 0 }
        return counted + max(0, end(now).timeIntervalSince(started))
    }

    /// Stops, and gives the seconds counted. Stopping again gives nothing.
    mutating func stop(_ now: Date = .now) -> Double {
        let total = seconds(now)
        (counted, started) = (0, nil)
        return total
    }
}

/// What a series' sessions add up to.
nonisolated struct ReadingSummary: Equatable, Sendable {
    struct Day: Identifiable, Equatable, Sendable {
        var day: Date
        var chapters: String
        var seconds: Double
        var id: Date { day }
    }

    /// Every second, however it was spent.
    var total = 0.0
    /// Seconds for one chapter. Nil when nothing was timed that can be relied on.
    var average: Double?
    /// Newest first.
    var days: [Day] = []
    /// By chapter, counting every copy of it.
    private var spent: [String: Double] = [:]
    private var slots: [String: String] = [:]

    func seconds(_ chapter: Chapter) -> Double? { spent[slots[chapter.id] ?? chapter.id] }

    init() {}

    /// `began` is when this app started keeping sessions. Before that, days come from when chapters were read, with no time.
    init(_ sessions: [ReadSession], record: SeriesRecord, began: Date, calendar: Calendar = .current) {
        slots = record.slots
        let known = Dictionary(record.chapters.map { ($0.id, $0) }) { first, _ in first }
        func slot(_ session: ReadSession) -> String { slots[session.chapter] ?? session.chapter }
        for session in sessions {
            total += session.seconds
            spent[slot(session), default: 0] += session.seconds
        }

        // Picking a chapter up again within a day is still the same read. Later than that is reading it again.
        var reads: [Double] = []
        for (_, group) in Dictionary(grouping: sessions.filter { record.marks[$0.chapter]?.finished == true }, by: slot) {
            var last: Date?
            for session in group.sorted(by: { $0.start < $1.start }) {
                if let last, session.start.timeIntervalSince(last) < 86_400 { reads[reads.count - 1] += session.seconds } else { reads.append(session.seconds) }
                last = session.start.addingTimeInterval(session.seconds)
            }
        }
        let fair = reads.filter { $0 >= ReadSession.shortest && $0 <= ReadSession.asleep }
        if !fair.isEmpty { average = fair.reduce(0, +) / Double(fair.count) }

        var lines: [Date: (seconds: Double, numbers: Set<Double>, names: [String])] = [:]
        func add(_ date: Date, _ seconds: Double, _ number: String?, _ name: String?) {
            let day = calendar.startOfDay(for: date)
            lines[day, default: (0, [], [])].seconds += seconds
            if let number = number.flatMap(Double.init) { lines[day]!.numbers.insert(number) }
            else if let name, !lines[day]!.names.contains(name) { lines[day]!.names.append(name) }
        }
        let timed = Set(sessions.map(slot))
        for session in sessions where session.seconds >= ReadSession.shortest {
            let chapter = known[session.chapter]
            add(session.start, session.seconds, chapter?.number ?? session.number, chapter?.title ?? session.title ?? "Oneshot")
        }
        for (id, mark) in record.marks where mark.isStarted && mark.byHand != true && mark.updatedAt < began && mark.updatedAt.timeIntervalSince1970 > 0 && !timed.contains(slots[id] ?? id) {
            add(mark.updatedAt, 0, known[id]?.number, known[id]?.title ?? "Earlier reading")
        }
        days = lines.map { Day(day: $0.key, chapters: Self.words($0.value.numbers, $0.value.names), seconds: $0.value.seconds) }.sorted { $0.day > $1.day }
    }

    /// "Chapters 333 to 371". One that's far from the rest was only skimmed, so it doesn't stretch this.
    static func words(_ numbers: Set<Double>, _ names: [String] = []) -> String {
        var list = numbers.sorted()
        guard !list.isEmpty else { return names.count == 1 ? names[0] : names.isEmpty ? "Reading" : "\(names.count) chapters" }
        while list.count > 2 {
            let low = list[1] - list[0], high = list[list.count - 1] - list[list.count - 2]
            let rest = low > high ? list[list.count - 1] - list[1] : list[list.count - 2] - list[0]
            guard max(low, high) > max(20, rest * 3) else { break }
            if low > high { list.removeFirst() } else { list.removeLast() }
        }
        func text(_ number: Double) -> String { number == number.rounded() ? "\(Int(number))" : "\(number)" }
        let first = text(list[0]), last = text(list[list.count - 1])
        return list.count == 1 ? "Chapter \(first)" : list.count == 2 ? "Chapters \(first) and \(last)" : "Chapters \(first) to \(last)"
    }
}

extension SeriesRecord {
    /// Gives every copy of a chapter the same name, the way `readable` treats them as one.
    nonisolated var slots: [String: String] {
        let restarts = chapters.restartsEachVolume
        return Dictionary(chapters.compactMap { chapter in
            chapter.number.map { (chapter.id, "\(chapter.language)|\(restarts ? chapter.volume ?? "" : "")|\($0)") }
        }) { first, _ in first }
    }
}

extension Double {
    /// Seconds as "45 min" or "1h 20m".
    nonisolated var spent: String {
        let minutes = Swift.max(1, Int((self / 60).rounded())), hours = minutes / 60, rest = minutes % 60
        return hours == 0 ? "\(minutes) min" : rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
    /// Seconds as "5.9 min".
    nonisolated var perChapter: String { "\((self / 60).formatted(.number.precision(.fractionLength(0...1)))) min" }
    /// A guess, so nothing finer than hours once it's long.
    nonisolated var estimate: String { self < 5400 ? "About \(spent)" : "About \(Int((self / 3600).rounded()))h" }
}
