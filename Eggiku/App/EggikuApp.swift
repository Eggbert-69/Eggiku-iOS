import EggikuMangaDex
import EggikuSourceAPI
import SwiftUI

@main
struct EggikuApp: App {
    @State private var settings: AppSettings
    @State private var library: LibraryStore
    @State private var downloads: DownloadStore

    init() {
        #if DEBUG
        if Demo.isOn {
            _settings = State(initialValue: Demo.settings())
            let library = Demo.library()
            _library = State(initialValue: library)
            _downloads = State(initialValue: DownloadStore(folder: URL.temporaryDirectory.appending(path: "demo-downloads-\(UUID().uuidString)"), sources: library.sources))
            return
        }
        #endif
        _settings = State(initialValue: AppSettings())
        let folder = URL.applicationSupportDirectory.appending(path: "Library")
        let sources = SourceRegistry(all: [MangaDexSource(transport: WebTransport()), LocalSource()])
        _library = State(initialValue: LibraryStore(folder: folder, sources: sources))
        _downloads = State(initialValue: DownloadStore(folder: .applicationSupportDirectory.appending(path: "Downloads"), sources: sources))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(library)
                .environment(downloads)
        }
    }
}

enum AppTab: String { case library, new, search }

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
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
        .task {
            await downloads.load()
            await library.load()
            #if DEBUG
            if Demo.isOn { await Demo.fill(library); if let start = Demo.tab { tab = start } }
            #endif
        }
    }
}
