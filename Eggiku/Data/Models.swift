import EggikuSourceAPI
import Foundation

nonisolated struct SeriesKey: Hashable, Codable, Sendable {
    var sourceID: String
    var seriesID: String
    /// Safe to use as a file name. Anything unusual gets a short code added, so two series never share a file.
    var fileName: String {
        let full = "\(sourceID)_\(seriesID)"
        let safe = String(full.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? $0 : "-" }.prefix(80))
        if safe == full { return safe }
        let code = full.utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        return "\(safe)-\(String(code, radix: 36))"
    }
}

extension Series {
    nonisolated var key: SeriesKey { SeriesKey(sourceID: sourceID, seriesID: id) }
}

extension Chapter {
    nonisolated var label: String {
        if let number { "Chapter \(number)" } else { title ?? "Oneshot" }
    }
}

nonisolated struct ReadMark: Codable, Hashable, Sendable {
    var page = 0
    /// How far through that page, 0 to 1, so folding or reopening lands on the same line.
    var offset = 0.0
    var pageCount = 0
    var finished = false
    var updatedAt = Date.distantPast
    /// Set when you marked it yourself rather than reading it. That doesn't move where you are.
    var byHand: Bool?
    /// False for a chapter you marked unread.
    var isStarted: Bool { finished || page > 0 || offset > 0 }
}

/// What the library grid needs. Chapters live in their own file per series.
nonisolated struct LibraryEntry: Codable, Hashable, Identifiable, Sendable {
    var series: Series
    var categories: [String] = ["Favorites"]
    var addedAt = Date.now
    var lastReadAt: Date?
    var total = 0
    var read = 0
    var nextLabel: String?
    /// Seconds spent reading it. Missing until it's been timed.
    var seconds: Double?
    /// Your usual seconds per chapter here, leaving out any you slept through.
    var pace: Double?

    var id: SeriesKey { series.key }
    var left: Int { max(0, total - read) }
    /// Seconds to read what's left. Nil when there's nothing left, or no pace to go by.
    var toFinish: Double? { left > 0 ? pace.map { $0 * Double(left) } : nil }
    /// The line under a cover.
    var status: String { total == 0 ? "No chapters" : left == 0 ? "Caught up" : "\(left) left" }
    var progress: Double { total == 0 ? 0 : Double(read) / Double(total) }
}

nonisolated struct SeriesRecord: Codable, Sendable {
    var chapters: [Chapter] = []
    var marks: [String: ReadMark] = [:]
    var foundAt: [String: Date] = [:]

    /// One readable copy of each chapter, newest first. Sources can list the same chapter from several groups.
    var readable: [Chapter] {
        let usable = chapters.filter { $0.externalURL == nil }
        let counts = Dictionary(usable.map { ($0.groups.first ?? "", 1) }, uniquingKeysWith: +)
        let restarts = usable.restartsEachVolume
        var seen: [String: Int] = [:]
        var result: [Chapter] = []
        for chapter in usable {
            guard let number = chapter.number else { result.append(chapter); continue }
            let slot = "\(chapter.language)|\(restarts ? chapter.volume ?? "" : "")|\(number)"
            if let index = seen[slot] {
                let current = result[index]
                let currentScore = (marks[current.id] != nil ? 1_000_000 : 0) + (counts[current.groups.first ?? ""] ?? 0)
                let score = (marks[chapter.id] != nil ? 1_000_000 : 0) + (counts[chapter.groups.first ?? ""] ?? 0)
                if score > currentScore { result[index] = chapter }
            } else {
                seen[slot] = result.count
                result.append(chapter)
            }
        }
        return result
    }

    /// The chapter to open next: one in progress, otherwise the first unread one after the last you read.
    var next: Chapter? {
        let list = readable
        func latest(byHand: Bool) -> Int? {
            list.indices.filter { index in marks[list[index].id].map { ($0.byHand == true) == byHand && (!byHand || $0.finished) } == true }
                .max { marks[list[$0].id]!.updatedAt < marks[list[$1].id]!.updatedAt }
        }
        guard let recent = latest(byHand: false) ?? latest(byHand: true) else { return list.last }
        if marks[list[recent].id]?.finished != true { return list[recent] }
        guard recent > 0 else { return list[0] }
        return list[..<recent].last { marks[$0.id]?.finished != true } ?? list[..<recent].last { marks[$0.id]?.byHand != true } ?? list[0]
    }
}

/// The last thing you read in one series.
nonisolated struct HistoryItem: Codable, Hashable, Identifiable, Sendable {
    var series: Series
    var chapter: Chapter
    var page = 0
    var pageCount = 0
    var finished = false
    var readAt: Date
    /// Seconds spent on the series that day.
    var spent: Double?
    var id: SeriesKey { series.key }

    init(series: Series, chapter: Chapter, mark: ReadMark) {
        (self.series, self.chapter, page, pageCount, finished, readAt) = (series, chapter, mark.page, mark.pageCount, mark.finished, mark.updatedAt)
    }
}

nonisolated struct NewChapter: Codable, Hashable, Identifiable, Sendable {
    var series: Series
    var chapter: Chapter
    var foundAt: Date
    var id: String { "\(series.sourceID)/\(chapter.id)" }
}
