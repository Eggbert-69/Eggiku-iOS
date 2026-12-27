import Foundation

/// Keeps requests under MangaDex's limits: about four a second, and 40 chapter openings a minute.
actor RequestPacer {
    private var nextStart = Date.distantPast
    private var openings: [Date] = []
    private var blockedUntil = Date.distantPast
    private let gap: TimeInterval

    init(gap: TimeInterval = 0.25) { self.gap = gap }

    func blocked() -> Date? { blockedUntil > .now ? blockedUntil : nil }
    func block(until date: Date) { blockedUntil = max(blockedUntil, date) }

    func wait(opening: Bool) async throws {
        var start = max(Date.now, nextStart)
        if opening {
            openings.removeAll { $0 < Date.now.addingTimeInterval(-60) }
            if openings.count >= 38 { start = max(start, openings[openings.count - 38].addingTimeInterval(60)) }
            openings.append(start)
        }
        // Reserved before sleeping, so calls that arrive together still take turns.
        nextStart = start.addingTimeInterval(gap)
        let delay = start.timeIntervalSinceNow
        if delay > 0 { try await Task.sleep(for: .seconds(delay)) }
    }
}
