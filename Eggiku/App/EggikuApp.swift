import EggikuMangaDex
import EggikuSourceAPI
import SwiftUI

@main
struct EggikuApp: App {
    @State private var settings: AppSettings
    @State private var library: LibraryStore
    @State private var downloads: DownloadStore
    @State private var server: HomeServer
    @State private var sync: SyncStore
    @State private var alerts: ChapterAlerts

    init() {
        let alerts = ChapterAlerts()
        alerts.listen()
        _alerts = State(initialValue: alerts)
        #if DEBUG
        if Demo.isOn {
            _settings = State(initialValue: Demo.settings())
            let library = Demo.library()
            let home = Demo.home(library)
            _server = State(initialValue: home.server)
            _sync = State(initialValue: home.sync)
            _library = State(initialValue: library)
            _downloads = State(initialValue: DownloadStore(folder: URL.temporaryDirectory.appending(path: "demo-downloads-\(UUID().uuidString)"), sources: library.sources))
            return
        }
        #endif
        _settings = State(initialValue: AppSettings())
        let folder = URL.applicationSupportDirectory.appending(path: "Library")
        let web = WebTransport()
        var builtIn: [any ComicSource] = [MangaDexSource(transport: web), LocalSource()]
        for provider in HomeProvider.allCases {
            builtIn.append(DirectSource(provider: provider, transport: web))
        }
        let sources = SourceRegistry(all: builtIn)
        let library = LibraryStore(folder: folder, sources: sources)
        _library = State(initialValue: library)
        _server = State(initialValue: HomeServer(registry: sources, secrets: KeychainSecrets()))
        _sync = State(initialValue: SyncStore(library: library, folder: .applicationSupportDirectory.appending(path: "Sync"), secrets: KeychainSecrets()))
        _downloads = State(initialValue: DownloadStore(folder: .applicationSupportDirectory.appending(path: "Downloads"), sources: sources))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(library)
                .environment(downloads)
                .environment(server)
                .environment(sync)
                .environment(alerts)
        }
        .backgroundTask(.appRefresh(ChapterAlerts.task)) { await alerts.run(library) }
    }
}

enum AppTab: String { case library, new, history, browse }

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(SyncStore.self) private var sync
    @Environment(ChapterAlerts.self) private var alerts
    @Environment(\.scenePhase) private var phase
    @State private var tab = AppTab.library

    var body: some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "books.vertical", value: .library) { ScreenStack { LibraryScreen() } }
            Tab("New", systemImage: "bell", value: .new) { ScreenStack { NewScreen() } }
            Tab("History", systemImage: "clock.arrow.circlepath", value: .history) { ScreenStack { HistoryScreen() } }
            Tab("Browse", systemImage: "square.grid.2x2", value: .browse) { ScreenStack { BrowseScreen() } }
        }
        .toolbarVerticalBehavior(.disabled)
        .tint(settings.glass.palette.ink)
        .environment(\.palette, settings.glass.palette)
        .preferredColorScheme(settings.glass.scheme)
        .animation(Motion.soft, value: settings.glass)
        .onChange(of: phase) {
            if phase == .active, library.loaded { Task { await catchUp() } }
            if phase == .background { alerts.schedule() }
        }
        .onChange(of: alerts.taps, initial: true) { if alerts.taps > 0 { tab = .new } }
        .alert("Something needs your attention", isPresented: Binding(get: { library.warning != nil }, set: { if !$0 { library.warning = nil } })) {
            Button("OK") {}
        } message: { Text(library.warning ?? "") }
        .task {
            await downloads.load()
            await library.load()
            await catchUp()
            #if DEBUG
            if Demo.isOn { Demo.fill(library); if let start = Demo.tab { tab = start } }
            #endif
        }
    }

    private func catchUp() async {
        await sync.sync()
        #if DEBUG
        if Demo.isOn { return }
        #endif
        await library.fetchMissing()
        await library.refreshIfOld()
    }
}
