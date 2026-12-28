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

nonisolated enum RestoreCheck: Error, Equatable {
    case unrated, adult
}

nonisolated extension DirectSource {
    /// A catalog's default display rating is not proof that a title is suitable for restore.
    func restoreSeries(_ title: BackupChoices.Title, allowUnrated: Bool = false) async throws -> Series? {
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
                if let text = row[field] as? String { return text.components(separatedBy: ",") }
                return (row[field] as? [Any] ?? []).flatMap { item -> [String] in
                    if let name = item as? String { return [name] }
                    guard let tag = item as? Row else { return [] }
                    return [tag["name"] as? String, tag["slug"] as? String].compactMap { $0 }
                }
            }
            guard !AdultTags.found(in: tags), row["isAdult"] as? Bool != true,
                  row["is_adult"] as? Bool != true, row["is_nsfw"] as? Bool != true else { return nil }
            let rating = (row["content_rating"] as? String)?.lowercased()
            let rated = rating == "safe" || rating == "suggestive"
            if let rating, !rated && !["", "unknown", "unrated"].contains(rating) { return nil }
            guard var result = entry(row), result.id == key else { throw SourceError.notFound }
            result.tags = tags
            let confirmed = row["isAdult"] as? Bool == false || row["is_adult"] as? Bool == false || rated
            if !confirmed { try checkUnrated(result, title, allowUnrated) }
            return result
        case .oneManga, .mangaDemon:
            let (result, rated) = try await htmlDetails(key, restoring: true)
            if !rated { try checkUnrated(result, title, allowUnrated) }
            return result
        }
    }

    private func checkUnrated(_ series: Series, _ title: BackupChoices.Title, _ approved: Bool) throws {
        // A redirect or a recycled slug must not apply approval to a different book.
        guard series.sourceID == id, series.id == title.seriesID,
              series.title.trimmingCharacters(in: .whitespacesAndNewlines)
                .caseInsensitiveCompare(title.title.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
        else { throw SourceError.notFound }
        guard approved else { throw RestoreCheck.unrated }
    }
}
