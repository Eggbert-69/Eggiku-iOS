import Foundation
import Observation

nonisolated enum ReadingMode: String, CaseIterable, Sendable {
    case scroll, pages
}

@Observable
final class AppSettings {
    var glass: GlassColor { didSet { defaults.set(glass.rawValue, forKey: "glass") } }
    var foldedMargin: Double { didSet { defaults.set(foldedMargin, forKey: "margin.folded") } }
    var unfoldedMargin: Double { didSet { defaults.set(unfoldedMargin, forKey: "margin.unfolded") } }
    var keepScreenOn: Bool { didSet { defaults.set(keepScreenOn, forKey: "screen.on") } }
    /// Minutes without a touch before reading time stops counting. 0 never stops.
    var idleMinutes: Int { didSet { defaults.set(idleMinutes, forKey: "reading.idle") } }
    var idleSeconds: Double? { idleMinutes > 0 ? Double(idleMinutes) * 60 : nil }
    /// Shows a page between chapters. Without it they run straight on.
    var endPage: Bool { didSet { defaults.set(endPage, forKey: "reading.end") } }
    /// Saves the next chapters of what's being read, on Wi-Fi.
    var savesNext: Bool { didSet { defaults.set(savesNext, forKey: "downloads.next") } }
    /// Deletes a download once you've read it to the end and left it.
    var deletesRead: Bool { didSet { defaults.set(deletesRead, forKey: "downloads.tidy") } }
    var readingMode: ReadingMode { didSet { defaults.set(readingMode.rawValue, forKey: "reading.mode") } }

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: ["screen.on": true, "reading.end": true, "reading.idle": 5, "downloads.next": true])
        glass = GlassColor(rawValue: defaults.string(forKey: "glass") ?? "") ?? .black
        foldedMargin = defaults.double(forKey: "margin.folded")
        unfoldedMargin = defaults.double(forKey: "margin.unfolded")
        keepScreenOn = defaults.bool(forKey: "screen.on")
        idleMinutes = defaults.integer(forKey: "reading.idle")
        endPage = defaults.bool(forKey: "reading.end")
        savesNext = defaults.bool(forKey: "downloads.next")
        deletesRead = defaults.bool(forKey: "downloads.tidy")
        readingMode = ReadingMode(rawValue: defaults.string(forKey: "reading.mode") ?? "") ?? .scroll
    }
}
