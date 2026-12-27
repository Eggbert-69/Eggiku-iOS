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

    init() {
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
        let sources = SourceRegistry(all: [MangaDexSource(transport: WebTransport()), LocalSource()])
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
        }
    }
}

enum AppTab: String { case library, new, search }

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(SyncStore.self) private var sync
    @Environment(\.scenePhase) private var phase
    @State private var tab = AppTab.library

    var body: some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "books.vertical", value: .library) { ScreenStack { LibraryScreen() } }
            Tab("New", systemImage: "bell", value: .new) { ScreenStack { NewScreen() } }
            Tab("Search", systemImage: "magnifyingglass", value: .search) { ScreenStack { SearchScreen() } }
        }
        .toolbarVerticalBehavior(.disabled)
        .tint(settings.glass.palette.ink)
        .environment(\.palette, settings.glass.palette)
        .preferredColorScheme(settings.glass.scheme)
        .animation(Motion.soft, value: settings.glass)
        .onChange(of: phase) { if phase == .active, library.loaded { Task { await catchUp() } } }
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
        await library.refreshIfOld()
    }
}
