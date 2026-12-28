import EggikuBackup
import EggikuSourceAPI
import Foundation

nonisolated extension AndroidCatalog {
    var sourceID: String {
        switch self {
        case .mangaDex: "mangadex"
        case .oneManga: HomeProvider.oneManga.sourceID
        case .atsumaru: HomeProvider.atsumaru.sourceID
        case .asuraScans: HomeProvider.asuraScans.sourceID
        case .mangaDemon: HomeProvider.mangaDemon.sourceID
        }
    }
}

nonisolated extension DirectSource {
    /// A catalog's default display rating is not proof that a title is suitable for restore.
    func restoreSeries(_ title: BackupChoices.Title) async throws -> Series? {
        let key = title.seriesID
        guard id == title.catalog.sourceID, valid(key) else { throw SourceError.notFound }
        switch provider {
        case .atsumaru, .asuraScans:
            let response: Row
            if provider == .atsumaru {
                response = try await json("/api/manga/page", ["id": key])
            } else {
                response = try await json("/api/series/" + key)
            }
            guard let row = response[provider == .atsumaru ? "mangaPage" : "series"] as? Row else {
                throw SourceError.badResponse
            }
            let tags = ["genres", "tags"].flatMap { field -> [String] in
                if let names = row[field] as? [String] { return names }
                return (row[field] as? [Row] ?? []).compactMap { $0["name"] as? String }
            }
            guard !AdultTags.found(in: tags), row["isAdult"] as? Bool != true,
                  row["is_adult"] as? Bool != true, row["is_nsfw"] as? Bool != true else { return nil }
            let rating = (row["content_rating"] as? String)?.lowercased()
            if let rating, !["safe", "suggestive"].contains(rating) { return nil }
            guard var result = entry(row), result.id == key else { throw SourceError.notFound }
            result.tags = tags
            let confirmed = row["isAdult"] as? Bool == false || row["is_adult"] as? Bool == false || rating != nil
            return confirmed ? result : nil
        case .oneManga, .mangaDemon:
            return try await htmlSeries(key, requireRating: true)
        }
    }
}
