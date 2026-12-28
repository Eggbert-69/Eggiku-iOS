import Foundation

/// Android extension identities. Never use a host or an arbitrary request URL supplied by a backup.
public enum AndroidCatalog: Int64, Sendable, CaseIterable {
    case mangaDex = 2_499_283_573_021_220_255
    case mangaDemon = 8_089_306_398_534_489_202
    case oneManga = 6_314_378_952_940_608_115
    case atsumaru = 6_354_986_011_843_597_399
    case asuraScans = 6_247_824_327_199_706_550

    public var name: String {
        switch self {
        case .mangaDex: "MangaDex"
        case .mangaDemon: "Manga Demon"
        case .oneManga: "1Manga.co"
        case .atsumaru: "Atsumaru"
        case .asuraScans: "Asura Scans"
        }
    }

    init?(source: Int64, label: String) {
        // Android extensions have shipped with multiple IDs. Keep the original
        // canonical keys so a backup containing both versions restores only once.
        let catalog: Self
        switch source {
        case 2_900_023_289_777_642_714: catalog = .mangaDemon
        case 2_327_480_808_438_768_017: catalog = .atsumaru
        default:
            guard let known = Self(rawValue: source) else { return nil }
            catalog = known
        }
        let lower = label.lowercased()
        let expected = catalog.name.lowercased()
        // Android backups carry no NSFW flag. Only accept known source names and IDs together.
        guard lower == expected || lower == expected + " (en)" else { return nil }
        self = catalog
    }

    private func parts(_ path: String) -> [String] {
        guard !path.hasPrefix("//"), path.utf8.count <= 1200 else { return [] }
        var fields = path.components(separatedBy: "/")
        if fields.first == "" { fields.removeFirst() }
        if fields.last == "" { fields.removeLast() }
        guard fields.allSatisfy({ value in
            guard let plain = value.removingPercentEncoding, !plain.isEmpty, plain != ".", plain != "..",
                  value.utf8.count <= 512 else { return false }
            return plain.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\?#:").union(.controlCharacters)) == nil
        }) else { return [] }
        return fields
    }

    public func seriesID(_ path: String) -> String? {
        let fields = parts(path)
        switch self {
        case .mangaDex: return AndroidMangaDex.seriesID(path)
        case .asuraScans:
            guard fields.count == 2, ["series", "comics"].contains(fields[0]) else { return nil }
            return fields[1]
        case .atsumaru:
            if fields.count == 1 { return fields[0] }
            guard (2...3).contains(fields.count), fields[0] == "manga" else { return nil }
            return fields[1]
        case .oneManga, .mangaDemon:
            guard fields.count == 2, fields[0] == "manga" else { return nil }
            return fields[1]
        }
    }

    public func chapterID(_ path: String, seriesID: String) -> String? {
        let fields = parts(path)
        switch self {
        case .mangaDex: return AndroidMangaDex.chapterID(path)
        case .asuraScans:
            guard fields.count == 4, ["series", "comics"].contains(fields[0]),
                  fields[1] == seriesID, fields[2] == "chapter" else { return nil }
            return seriesID + "/" + fields[3]
        case .atsumaru:
            guard fields.count == 2, fields[0] == seriesID else { return nil }
            return seriesID + "/" + fields[1]
        case .oneManga:
            let pair = fields.first == "chapter" && fields.count == 3 ? Array(fields.dropFirst()) : fields
            guard pair.count == 2, pair[0] == seriesID, pair[1].hasPrefix("chapter-"), pair[1].count > 8 else { return nil }
            return seriesID + "/" + String(pair[1].dropFirst(8))
        case .mangaDemon:
            guard path.hasPrefix("/chaptered.php?"), let items = URLComponents(string: path)?.queryItems,
                  let manga = items.first(where: { $0.name == "manga" })?.value, Int(manga) != nil,
                  let number = items.first(where: { $0.name == "chapter" })?.value,
                  parts(number) == [number], !number.isEmpty else { return nil }
            return manga + "/" + number
        }
    }
}
