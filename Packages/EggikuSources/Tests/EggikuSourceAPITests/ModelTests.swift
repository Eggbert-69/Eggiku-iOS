import Foundation
import Testing
@testable import EggikuSourceAPI

@Test func searchDefaultsAreEnglishAndNotExplicit() {
    let query = SearchQuery(text: "a")
    #expect(query.languages == ["en"])
    #expect(query.ratings == [.safe, .suggestive])
}

@Test func seriesSurvivesSaving() throws {
    let series = Series(id: "1", sourceID: "test", title: "A", tags: ["b"], status: .ongoing)
    let copy = try JSONDecoder().decode(Series.self, from: JSONEncoder().encode(series))
    #expect(copy == series)
}
