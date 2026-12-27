import EggikuSourceAPI
import Foundation

/// Keeps requests under MangaDex's limits: about four a second, and 40 chapter openings a minute.
actor RequestPacer {
    /// Waits this short are sat out quietly. Longer ones are reported.
    static let shortWait: TimeInterval = 10
    private var nextStart = Date.distantPast
    private var openings: [Date] = []
    private var blockedUntil = Date.distantPast
    private let gap: TimeInterval

    init(gap: TimeInterval = 0.25) { self.gap = gap }

    func block(until date: Date) { blockedUntil = max(blockedUntil, date) }

    /// Returns when a request may go out now. Everything is checked again after each sleep,
    /// because a limit can arrive, or the phone can wake up, in the meantime.
    func wait(opening: Bool) async throws {
        while true {
            try Task.checkCancellation()
            let now = Date.now
            if blockedUntil.timeIntervalSince(now) > Self.shortWait { throw SourceError.rateLimited(retryAt: blockedUntil) }
            var start = max(nextStart, blockedUntil)
            if opening {
                openings.removeAll { $0 < now.addingTimeInterval(-60) }
                if openings.count >= 38 { start = max(start, openings[openings.count - 38].addingTimeInterval(60)) }
            }
            if start <= now {
                nextStart = now.addingTimeInterval(gap)
                if opening { openings.append(now) }
                return
            }
            try await Task.sleep(for: .seconds(start.timeIntervalSince(now) + 0.001))
        }
    }
}
