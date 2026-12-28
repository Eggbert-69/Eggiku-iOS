import EggikuBackup
import EggikuMangaDex
import EggikuSourceAPI
import Foundation

/// MangaDex restore and sync require a rating confirmed by MangaDex.
/// Anything unrated counts as adult.
enum SafeSeries {
    static let sourceID = "mangadex"
    /// How many series can be synced.
    static let syncLimit = 25

    static func isSafe(_ series: Series) -> Bool {
        series.sourceID == sourceID && [.safe, .suggestive].contains(series.rating) && !AdultTags.found(in: series.tags)
    }
}
