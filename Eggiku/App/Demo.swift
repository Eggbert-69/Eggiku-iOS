#if DEBUG
import EggikuSourceAPI
import SwiftUI

/// Opens a chosen screen with made-up series. Used only for test builds: `-demo series -glass red`.
enum Demo {
    private static func argument(_ name: String) -> String? {
        let all = ProcessInfo.processInfo.arguments
        guard let index = all.firstIndex(of: "-\(name)"), index + 1 < all.count else { return nil }
        return all[index + 1]
    }
    /// Set by tests, which can't pass launch arguments for each screen.
    static var forced: String?
    static var screen: String? { forced ?? argument("demo") }
    static var isOn: Bool { screen != nil }
    static var tab: AppTab? { screen.flatMap(AppTab.init) }

    static func settings() -> AppSettings {
        let defaults = UserDefaults(suiteName: "demo")!
        defaults.removePersistentDomain(forName: "demo")
        let settings = AppSettings(defaults: defaults)
        settings.glass = argument("glass").flatMap(GlassColor.init) ?? .black
        return settings
    }

    static func library() -> LibraryStore {
        let folder = URL.temporaryDirectory.appending(path: "demo-\(UUID().uuidString)")
        return LibraryStore(folder: folder, sources: SourceRegistry(all: [DemoSource()]))
    }

    static func fill(_ library: LibraryStore) {
        library.fillDemo()
        guard argument("turn") != nil else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
    }

    static func follow(path: Binding<[SeriesRoute]>, reader: Binding<ReaderRoute?>, settings: Binding<Bool>) async {
        guard let screen, ["series", "reader", "options", "settings"].contains(screen) else { return }
        try? await Task.sleep(for: .seconds(1.5))
        switch screen {
        case "series": path.wrappedValue = [SeriesRoute(series: DemoSource.series(0), zoomID: "hero")]
        case "settings": settings.wrappedValue = true
        default:
            let chapter = DemoSource.chapters(0).first { $0.number == "393" }!
            reader.wrappedValue = ReaderRoute(series: DemoSource.series(0), chapter: chapter, zoomID: "hero")
        }
    }
}
#endif
