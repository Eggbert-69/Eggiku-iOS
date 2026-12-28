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
    static var forcedGlass: GlassColor?
    static var screen: String? { forced ?? argument("demo") }
    static var isOn: Bool { screen != nil }
    /// The Library partway down.
    static var isScrolled: Bool { screen == "scrolled" }
    static var tab: AppTab? { screen.flatMap { $0.contains("history") ? .history : AppTab(rawValue: $0) } }

    static func settings() -> AppSettings {
        let defaults = UserDefaults(suiteName: "demo")!
        defaults.removePersistentDomain(forName: "demo")
        let settings = AppSettings(defaults: defaults)
        settings.glass = forcedGlass ?? argument("glass").flatMap(GlassColor.init) ?? .black
        return settings
    }

    static func library() -> LibraryStore {
        let folder = URL.temporaryDirectory.appending(path: "demo-\(UUID().uuidString)")
        var sources: [any ComicSource] = [DemoSource()]
        if screen == "browse" {
            for provider in HomeProvider.allCases {
                sources.append(DirectSource(provider: provider, transport: OfflineCatalog()))
            }
        }
        return LibraryStore(folder: folder, sources: SourceRegistry(all: sources))
    }

    private nonisolated struct OfflineCatalog: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw SourceError.offline
        }
    }

    /// Nothing here is connected or kept.
    static func home(_ library: LibraryStore) -> (server: HomeServer, sync: SyncStore) {
        let defaults = UserDefaults(suiteName: "demo")!, secrets = MemorySecrets()
        let folder = URL.temporaryDirectory.appending(path: "demo-sync-\(UUID().uuidString)")
        return (HomeServer(registry: library.sources, secrets: secrets, defaults: defaults), SyncStore(library: library, folder: folder, secrets: secrets, defaults: defaults))
    }

    static func fill(_ library: LibraryStore) {
        library.fillDemo()
        if screen == "emptyhistory" { Task { await library.clearHistory() } }
        guard argument("turn") != nil else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
    }

    /// Plays the main transitions, with a still moment between each, so they can be recorded.
    private static var toured = false
    private static func tour(path: Binding<[Route]>, reader: Binding<ReaderRoute?>, settings: Binding<Bool>) async {
        guard !toured else { return }
        toured = true
        let series = DemoSource.series(0)
        let chapter = DemoSource.chapters(0).first { $0.number == "393" }!
        let steps: [() -> Void] = [
            { path.wrappedValue = [.series(SeriesRoute(series: series, zoomID: "hero"))] },
            { reader.wrappedValue = ReaderRoute(series: series, chapter: chapter, zoomID: "series-cover") },
            { reader.wrappedValue = nil },
            { path.wrappedValue = [] },
            { reader.wrappedValue = ReaderRoute(series: series, chapter: chapter, zoomID: "hero") },
            { reader.wrappedValue = nil },
            { settings.wrappedValue = true },
            { settings.wrappedValue = false },
        ]
        try? await Task.sleep(for: .seconds(6))
        // Slow motion, so a slow recorder still catches each movement.
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows { window.layer.speed = 0.2 }
        }
        for step in steps {
            step()
            try? await Task.sleep(for: .seconds(6))
        }
    }

    static func follow(path: Binding<[Route]>, reader: Binding<ReaderRoute?>, settings: Binding<Bool>) async {
        if screen == "tour" { return await tour(path: path, reader: reader, settings: settings) }
        guard let screen, ["series", "about", "source", "reader", "end", "options", "settings"].contains(screen) || screen.hasPrefix("settings-") else { return }
        try? await Task.sleep(for: .seconds(1.5))
        switch screen {
        case "series", "about": path.wrappedValue = [.series(SeriesRoute(series: DemoSource.series(0), zoomID: "hero"))]
        case "source": path.wrappedValue = [.source("demo", .popular)]
        case _ where screen.hasPrefix("settings"): settings.wrappedValue = true
        default:
            let chapter = DemoSource.chapters(0).first { $0.number == "393" }!
            reader.wrappedValue = ReaderRoute(series: DemoSource.series(0), chapter: chapter, zoomID: "hero")
        }
    }
}
#endif
