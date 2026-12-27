import EggikuBackup
import EggikuMangaDex
import EggikuSourceAPI
import Foundation

/// The one rule for what may be restored or synced: a MangaDex series whose rating MangaDex itself confirms.
/// Anything unrated counts as adult.
enum SafeSeries {
    static let sourceID = "mangadex"
    /// How many series can be restored at once, or synced.
    static let limit = 25

    static func isSafe(_ series: Series) -> Bool {
        series.sourceID == sourceID && [.safe, .suggestive].contains(series.rating) && !AdultTags.found(in: series.tags)
    }
}
