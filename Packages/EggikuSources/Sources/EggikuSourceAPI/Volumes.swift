extension Collection where Element == Chapter {
    /// True for series that start again at chapter 1 in each volume.
    public var restartsEachVolume: Bool {
        var volumes: [String: Set<String>] = [:]
        for chapter in self {
            guard let number = chapter.number, let volume = chapter.volume else { continue }
            // One group using a number twice, or two different chapter 1s from anyone.
            volumes["\(chapter.groups)|\(number)", default: []].insert(volume)
            if number == "1" { volumes["1", default: []].insert(volume) }
        }
        return volumes.values.contains { $0.count > 1 }
    }
}
