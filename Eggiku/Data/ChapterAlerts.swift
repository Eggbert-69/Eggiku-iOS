import BackgroundTasks
import EggikuSourceAPI
import Foundation
import Observation
import UserNotifications

/// Looks for new chapters while Eggiku is closed, and tells you about them. iOS decides exactly when.
@Observable
final class ChapterAlerts: NSObject, UNUserNotificationCenterDelegate {
    static let task = "app.eggiku.phone.check"

    private(set) var isOn: Bool
    /// iPhone's own notification setting for Eggiku is off.
    private(set) var isRefused = false
    /// Goes up each time you tap an alert.
    private(set) var taps = 0

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isOn = defaults.bool(forKey: "alerts.on")
        super.init()
    }

    /// Has to happen before the app finishes opening, or a tap that opened it is lost.
    func listen() { UNUserNotificationCenter.current().delegate = self }

    func turn(_ on: Bool) async {
        isRefused = false
        var allowed = false
        if on {
            allowed = (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
            isRefused = !allowed
        }
        isOn = on && allowed
        defaults.set(isOn, forKey: "alerts.on")
        if isOn { schedule() } else { BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.task) }
    }

    func schedule() {
        guard isOn else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.task)
        request.earliestBeginDate = .now.addingTimeInterval(4 * 3600)
        try? BGTaskScheduler.shared.submit(request)
    }

    func run(_ library: LibraryStore) async {
        guard isOn else { return }
        schedule()
        guard let words = Self.words(for: await library.checkInBackground()) else { return }
        let content = UNMutableNotificationContent()
        content.title = words.title
        content.body = words.body
        content.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// One alert however many chapters there are.
    static func words(for found: [NewChapter]) -> (title: String, body: String)? {
        guard let first = found.first else { return nil }
        if found.count == 1 { return (first.series.title, "\(first.chapter.label) is out") }
        var seen: Set<SeriesKey> = []
        let titles = found.filter { seen.insert($0.series.key).inserted }.map(\.series.title)
        if titles.count == 1 { return (titles[0], "\(found.count) new chapters") }
        let more = titles.count - 3
        return ("\(found.count) new chapters", titles.prefix(3).joined(separator: ", ") + (more > 0 ? " and \(more) more" : ""))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        Task { @MainActor in self.taps += 1 }
        done()
    }
}
