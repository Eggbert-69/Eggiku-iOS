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

    var id: SeriesKey { series.key }
    var left: Int { max(0, total - read) }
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
        // Some series start again at chapter 1 in each volume.
        var volumes: [String: Set<String>] = [:]
        for chapter in usable {
            if let number = chapter.number, let volume = chapter.volume { volumes["\(chapter.groups)|\(number)", default: []].insert(volume) }
        }
        let restarts = volumes.values.contains { $0.count > 1 }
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

    /// The chapter to open next: one in progress, otherwise the one after the last finished.
    var next: Chapter? {
        let list = readable
        let recent = list.enumerated().max { (marks[$0.element.id]?.updatedAt ?? .distantPast) < (marks[$1.element.id]?.updatedAt ?? .distantPast) }
        guard let recent, let mark = marks[recent.element.id] else { return list.last }
        if !mark.finished { return recent.element }
        return recent.offset > 0 ? list[recent.offset - 1] : recent.element
    }
}

nonisolated struct NewChapter: Codable, Hashable, Identifiable, Sendable {
    var series: Series
    var chapter: Chapter
    var foundAt: Date
    var id: String { "\(series.sourceID)/\(chapter.id)" }
}
