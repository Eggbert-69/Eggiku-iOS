import EggikuSourceAPI
import Foundation
import Observation

/// The places comics come from: the built-in ones, and any you choose from your home server.
@Observable
final class SourceRegistry {
    let builtIn: [any ComicSource]
    var home: [any ComicSource] = []
    var all: [any ComicSource] { builtIn + home }

    init(all: [any ComicSource]) { builtIn = all }

    func source(_ id: String) -> (any ComicSource)? { all.first { $0.id == id } }
}
