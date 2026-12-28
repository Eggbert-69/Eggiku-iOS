import Foundation

public struct AndroidChapter: Sendable, Hashable {
    public var url = ""
    public var name = ""
    public var read = false
    public var lastPageRead = 0
    public var changedAt = Date.distantPast
    public var version: Int64 = 0
    /// Nil when Android couldn't work one out.
    public var number: String?
}

public struct AndroidTitle: Sendable, Hashable {
    public var source: Int64 = 0
    public var url = ""
    public var title = ""
    public var genres: [String] = []
    /// Left out of the file when true.
    public var favorite = true
    public var categories: [Int64] = []
    /// Seconds, exactly as stored.
    public var lastModified: Int64 = 0
    public var version: Int64 = 0
    public var chapters: [AndroidChapter] = []
    /// When each chapter was last read, by chapter address.
    public var history: [String: Date] = [:]
    /// Seconds spent reading each chapter, by chapter address.
    public var durations: [String: Double] = [:]
    /// Your own 1 to 5 stars. 0 is none.
    public var rating = 0

    public var key: String { "\(source)|\(url)" }
}

/// The parts of an Eggiku for Android backup this app uses. Settings, trackers and the rest are never read.
public struct AndroidBackup: Sendable {
    public var titles: [AndroidTitle] = []
    public var categories: [Int64: String] = [:]
    public var sourceNames: [Int64: String] = [:]
    /// Titles another device deleted. Only sync replies have these.
    public var deletedTitles: Set<String> = []

    public init() {}

    /// With `only`, chapters and history are read just for those titles and every other title is dropped.
    public init(data: Data, only: Set<String>? = nil) throws {
        try WireReader.each(ArraySlice(data)) { field in
            switch field.number {
            case 1:
                if let only {
                    let head = try AndroidTitle(field.bytes, headOnly: true)
                    guard only.contains(head.key) else { return }
                }
                titles.append(try AndroidTitle(field.bytes, headOnly: false))
            case 2:
                var name = "", order: Int64 = 0
                try WireReader.each(field.bytes) { if $0.number == 1 { name = $0.text } else if $0.number == 2 { order = $0.int } }
                if !name.isEmpty { categories[order] = name }
            case 101:
                var name = "", id: Int64 = 0
                try WireReader.each(field.bytes) { if $0.number == 1 { name = $0.text } else if $0.number == 2 { id = $0.int } }
                sourceNames[id] = name
            case 11000:
                var kind = "", key = ""
                try WireReader.each(field.bytes) { if $0.number == 1 { kind = $0.text } else if $0.number == 2 { key = $0.text } }
                if kind == "manga" { deletedTitles.insert(key) }
            default: break
            }
        }
    }
}

/// Android stores seconds in most places and milliseconds in a few.
private func date(_ value: Int64) -> Date {
    guard value > 0 else { return .distantPast }
    return Date(timeIntervalSince1970: value >= 100_000_000_000 ? Double(value) / 1000 : Double(value))
}

extension AndroidTitle {
    init(_ data: ArraySlice<UInt8>, headOnly: Bool) throws {
        try WireReader.each(data) { field in
            switch field.number {
            case 1: source = field.int
            case 2: url = field.text
            case _ where headOnly: break
            case 3: title = field.text
            case 7: genres.append(field.text)
            case 16: chapters.append(try AndroidChapter(field.bytes))
            case 17: categories += try field.numbers()
            case 100: favorite = field.value != 0
            case 104:
                var url = "", last: Int64 = 0, spent: Int64 = 0
                try WireReader.each(field.bytes) {
                    switch $0.number {
                    case 1: url = $0.text
                    case 2: last = $0.int
                    case 3: spent = $0.int
                    default: break
                    }
                }
                if last > 0 { history[url] = date(last) }
                // Kept in milliseconds. More than a month on one chapter can't be right.
                if spent >= 1000, spent < 2_678_400_000 { durations[url] = Double(spent) / 1000 }
            case 106: lastModified = field.int
            case 109: version = field.int
            case 1102: rating = (1...5).contains(field.int) ? Int(field.int) : 0
            default: break
            }
        }
    }
}

extension AndroidChapter {
    init(_ data: ArraySlice<UInt8>) throws {
        try WireReader.each(data) { field in
            switch field.number {
            case 1: url = field.text
            case 2: name = field.text
            case 4: read = field.value != 0
            case 6: lastPageRead = max(0, Int(field.int))
            case 9:
                let value = Float(bitPattern: UInt32(truncatingIfNeeded: field.value))
                if value.isFinite, value >= 0, value < 100_000 { number = value == value.rounded() ? "\(Int(value))" : "\(value)" }
            case 11: changedAt = date(field.int)
            case 12: version = field.int
            default: break
            }
        }
    }
    public var hasProgress: Bool { read || lastPageRead > 0 }
}

/// How Eggiku for Android names MangaDex and its titles.
public enum AndroidMangaDex {
    public static let source: Int64 = 2_499_283_573_021_220_255

    private static func id(_ url: String, after folders: Set<String>) -> String? {
        let parts = url.split(separator: "/")
        guard parts.count >= 2, folders.contains(String(parts[0])), let id = UUID(uuidString: String(parts[1])) else { return nil }
        return id.uuidString.lowercased()
    }
    public static func seriesID(_ url: String) -> String? { id(url, after: ["manga", "title"]) }
    public static func chapterID(_ url: String) -> String? { id(url, after: ["chapter"]) }
    public static func key(seriesID: String) -> String { "\(source)|/manga/\(seriesID)" }
}

public enum AdultTags {
    private static let words: Set = ["hentai", "smut", "adult", "erotica", "erotic", "pornographic", "porn", "nsfw", "18+", "r18", "r-18", "mature"]

    /// Any tag that marks a title as adult, including forms like "Content rating: Erotica".
    public static func found(in tags: [String]) -> Bool {
        tags.contains { tag in
            let tag = tag.lowercased().trimmingCharacters(in: .whitespaces)
            return words.contains(tag) || words.contains(tag.split(separator: ":").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "")
        }
    }
}

/// What a backup offers. Only titles that could be positively matched are listed. Nothing is guessed.
public struct BackupChoices: Sendable {
    public struct Title: Sendable, Identifiable, Hashable {
        /// Keep old MangaDex selection keys stable. All other keys include their source.
        public var catalog: AndroidCatalog
        public var seriesID: String
        public var legacySlug: String?
        public var id: String
        public var title: String
        public var categories: [String]
        public var chapters: [AndroidChapter]
        public var history: [String: Date]
        public var durations: [String: Double] = [:]
        public var rating = 0
        public var readCount: Int { chapters.count(where: \.read) }
    }

    /// How many series were left out because this app doesn't have their source.
    public struct MissingSource: Sendable, Identifiable, Hashable {
        public var id: Int64
        public var name: String
        public var count: Int
    }

    public private(set) var titles: [Title] = []
    /// Everything with reading times, dates or stars, in the Android library or not. For series that are already on this phone.
    public private(set) var timed: [Title] = []
    /// Every category in the backup, in its order, including ones nothing here belongs to.
    public private(set) var categories: [String] = []
    /// Most series first.
    public private(set) var missingSources: [MissingSource] = []
    public private(set) var notInLibrary = 0
    public private(set) var unnamedSource = 0
    public private(set) var otherSource = 0
    public private(set) var adult = 0
    public private(set) var unreadable = 0

    public init(_ backup: AndroidBackup) {
        for (_, name) in backup.categories.sorted(by: { $0.key < $1.key }) where !categories.contains(name) { categories.append(name) }
        var missing: [Int64: MissingSource] = [:]
        var seen = Set<String>()
        for title in backup.titles {
            let source = (backup.sourceNames[title.source] ?? "").trimmingCharacters(in: .whitespaces)
            if !title.history.isEmpty || !title.durations.isEmpty || title.rating > 0,
               let catalog = AndroidCatalog(source: title.source, label: source), let key = catalog.seriesID(title.url) {
                timed.append(Title(catalog: catalog, seriesID: key, id: "\(catalog.rawValue)|\(key)", title: title.title, categories: [],
                                   chapters: title.chapters, history: title.history, durations: title.durations, rating: title.rating))
            }
            if !title.favorite { notInLibrary += 1
            } else if source.isEmpty { unnamedSource += 1
            } else if AndroidCatalog(source: title.source, label: source) == nil {
                otherSource += 1
                missing[title.source, default: MissingSource(id: title.source, name: source, count: 0)].count += 1
            } else if AdultTags.found(in: title.genres) { adult += 1
            } else if let catalog = AndroidCatalog(source: title.source, label: source),
                      let key = catalog.seriesID(title.url), !title.title.isEmpty {
                let id = catalog == .mangaDex ? key : "\(catalog.rawValue)|\(key)"
                guard seen.insert(id).inserted else { unreadable += 1; continue }
                let path = title.url.split(separator: "/")
                let slug = catalog == .atsumaru && path.count == 3 ? String(path[2]) : nil
                titles.append(Title(catalog: catalog, seriesID: key, legacySlug: slug, id: id, title: title.title,
                                    categories: title.categories.compactMap { backup.categories[$0] },
                                    chapters: title.chapters, history: title.history, durations: title.durations, rating: title.rating))
            } else { unreadable += 1 }
        }
        missingSources = missing.values.sorted { ($1.count, $0.name, $0.id) < ($0.count, $1.name, $1.id) }
        titles.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
}
