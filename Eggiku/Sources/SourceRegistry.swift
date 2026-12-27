import EggikuSourceAPI
import Foundation

/// The places comics come from. Built in, so there is nothing to install.
struct SourceRegistry {
    let all: [any ComicSource]

    func source(_ id: String) -> (any ComicSource)? { all.first { $0.id == id } }
}
