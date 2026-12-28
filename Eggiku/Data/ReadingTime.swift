import EggikuSourceAPI
import Foundation

/// What you read on one day.
nonisolated struct ReadingDay: Codable, Hashable, Sendable {
    var seconds = 0.0
    var chapters = 0

    /// The name a day is saved under, in your own time zone.
    static func name(_ date: Date = .now) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

/// Counts time only while you're really reading. If nothing moves for 30 seconds it stops, and carries on at the next touch.
/// The same rule as Eggiku for Android, so times from both mean the same thing.
nonisolated struct ReadClock: Sendable {
    static let idle = 30.0
    private var counted = 0.0
    private var started: Date?
    private var active = Date.distantPast

    var isRunning: Bool { started != nil }

    mutating func start(_ now: Date = .now) { (counted, started, active) = (0, now, now) }

    /// You touched something, or the page moved.
    mutating func ping(_ now: Date = .now) {
        guard let started else { return }
        let end = min(now, active.addingTimeInterval(Self.idle))
        if end < now {
            counted += max(0, end.timeIntervalSince(started))
            self.started = now
        }
        active = now
    }

    /// Stops, and gives the seconds counted. Stopping again gives nothing.
    mutating func stop(_ now: Date = .now) -> Double {
        guard let started else { return 0 }
        let total = counted + max(0, min(now, active.addingTimeInterval(Self.idle)).timeIntervalSince(started))
        (counted, self.started) = (0, nil)
        return total
    }
}

/// The time spent on one series.
nonisolated struct SeriesTime: Equatable, Sendable {
    /// A chapter "read" for longer than this was probably left open, so it isn't used for averages.
    static let asleep = 2.0 * 3600
    var total = 0.0
    var chapters = 0
    var average: Double?
    var longest: Double?

    init(_ times: [String: Double]?) {
        let timed = (times ?? [:]).values.filter { $0 >= 1 }, awake = timed.filter { $0 <= Self.asleep }
        total = timed.reduce(0, +)
        chapters = timed.count
        guard !awake.isEmpty else { return }
        average = awake.reduce(0, +) / Double(awake.count)
        longest = awake.max()
    }
}

extension Double {
    /// Seconds as "45 min", "3 h 20 min" or "12 h".
    nonisolated var readingTime: String {
        guard self >= 60 else { return "Under a minute" }
        let minutes = Int((self / 60).rounded(.up)), hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        if hours >= 10 || rest == 0 { return "\((rest >= 30 && hours >= 10 ? hours + 1 : hours).formatted()) h" }
        return "\(hours) h \(rest) min"
    }
}

extension LibraryStore {
    /// Used until you've read enough here to know your own pace.
    static let usualChapter = 5.0 * 60

    private func days(_ count: Int, before now: Date) -> [ReadingDay] {
        (0..<count).compactMap { Calendar.current.date(byAdding: .day, value: -$0, to: now).flatMap { reading[ReadingDay.name($0)] } }
    }

    func readingTime(days count: Int, now: Date = .now) -> Double { days(count, before: now).reduce(0) { $0 + $1.seconds } }
    func chaptersRead(days count: Int, now: Date = .now) -> Int { days(count, before: now).reduce(0) { $0 + $1.chapters } }

    /// Your pace over the last four months.
    func secondsPerChapter(now: Date = .now) -> Double {
        let recent = days(120, before: now)
        let chapters = recent.reduce(0) { $0 + $1.chapters }, seconds = recent.reduce(0) { $0 + $1.seconds }
        guard chapters >= 5, seconds > 0 else { return Self.usualChapter }
        return min(3600, max(30, seconds / Double(chapters)))
    }

    /// Seconds to read everything that's left, using this series' own pace when it has one.
    func catchUp(_ entry: LibraryEntry, usual: Double? = nil) -> Double {
        Double(entry.left) * (entry.pace ?? usual ?? secondsPerChapter())
    }

    /// The day you'd finish that much at your pace over the last two weeks. Nil if you haven't read much lately, or it's over a year away.
    func doneBy(_ seconds: Double, now: Date = .now) -> Date? {
        let perDay = readingTime(days: 14, now: now) / 14
        guard seconds > 0, perDay > 60 else { return nil }
        let days = max(1, Int((seconds / perDay).rounded(.up)))
        return days > 365 ? nil : Calendar.current.date(byAdding: .day, value: days - 1, to: now)
    }

    /// Days in a row with a chapter finished or five minutes read. Today doesn't break it until it's over.
    func streak(now: Date = .now) -> Int {
        func counts(_ back: Int) -> Bool {
            guard let date = Calendar.current.date(byAdding: .day, value: -back, to: now), let day = reading[ReadingDay.name(date)] else { return false }
            return day.chapters > 0 || day.seconds >= 300
        }
        let first = counts(0) ? 0 : 1
        var back = first
        while counts(back) { back += 1 }
        return back - first
    }
}
