import EggikuSuwayomi
import Testing
@testable import Eggiku

@MainActor @Suite struct HomeProviderTests {
    @Test func homeProvidersMatchOnlyEligibleEnglishExtensions() {
        for provider in HomeProvider.allCases {
            let name = provider.rawValue
            let english = ServerSource(id: "1", name: name.lowercased(), language: "EN", isAdult: false)
            let other = ServerSource(id: "2", name: name, language: "fr", isAdult: false)
            let restricted = ServerSource(id: "3", name: name, language: "en", isAdult: true)
            let similar = ServerSource(id: "4", name: name + " Extra", language: "en", isAdult: false)
            let duplicate = ServerSource(id: "5", name: name, language: "en", isAdult: false)
            #expect(provider.matches(in: [other, restricted, similar]).isEmpty)
            #expect(provider.matches(in: [english, other]) == [english])
            #expect(provider.matches(in: [english, duplicate]).count == 2)
        }
    }
}
