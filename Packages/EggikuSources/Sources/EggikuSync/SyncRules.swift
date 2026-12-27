import EggikuBackup
import Foundation

/// Where you are in a chapter, as both phones understand it.
public struct SyncPlace: Codable, Hashable, Sendable {
    public var page: Int
    public var finished: Bool
    public init(page: Int, finished: Bool) {
        // Phones store different pages for a finished chapter, so the page doesn't count then.
        self.page = finished ? 0 : max(0, page)
        self.finished = finished
    }
    var isStart: Bool { page == 0 && !finished }
    /// Used only when both changed in the same second.
    func isFurther(than other: SyncPlace) -> Bool { finished != other.finished ? finished : page > other.page }
}

public struct SyncMark: Hashable, Sendable {
    public var place: SyncPlace
    public var at: Date
    public init(place: SyncPlace, at: Date) {
        self.place = place
        self.at = at
    }
}

public enum SyncStep: Equatable, Sendable {
    /// Nothing to do, and nothing known yet.
    case none
    case same(SyncPlace)
    case take(SyncMark)
    case send(SyncMark, version: Int64)
    /// The shared library doesn't have this chapter yet.
    case wait
}

public enum SyncRules {
    /// `agreed` is what both sides had after the last sync. It shows which side really moved, since Android
    /// also changes a chapter's time for reasons other than reading.
    public static func step(phone: SyncMark?, shared: AndroidChapter?, agreed: SyncPlace?, now: Date = .now) -> SyncStep {
        guard let shared else { return phone == nil ? .none : .wait }
        let there = SyncPlace(page: shared.lastPageRead, finished: shared.read)
        // A clock that runs ahead must not win forever.
        let sharedMark = SyncMark(place: there, at: min(shared.changedAt, now))
        guard let phone else { return there.isStart ? .none : .take(sharedMark) }
        if phone.place == there { return .same(there) }
        let send = SyncStep.send(SyncMark(place: phone.place, at: min(phone.at, now)), version: shared.version + 1)
        if let agreed {
            if there == agreed { return send }
            if phone.place == agreed { return .take(sharedMark) }
        } else if there.isStart {
            return send
        }
        let a = phone.at.timeIntervalSince1970.rounded(.down), b = shared.changedAt.timeIntervalSince1970.rounded(.down)
        if a != b { return a > b ? send : .take(sharedMark) }
        return phone.place.isFurther(than: there) ? send : .take(sharedMark)
    }
}
