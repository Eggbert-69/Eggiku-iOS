import EggikuSourceAPI
import SwiftUI

@main
struct EggikuApp: App {
    @State private var settings: AppSettings
    @State private var library: LibraryStore

    init() {
        #if DEBUG
        if Demo.isOn {
            _settings = State(initialValue: Demo.settings())
            _library = State(initialValue: Demo.library())
            return
        }
        #endif
        _settings = State(initialValue: AppSettings())
        let folder = URL.applicationSupportDirectory.appending(path: "Library")
        _library = State(initialValue: LibraryStore(folder: folder, sources: SourceRegistry(all: [])))
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(library)
        }
    }
}

enum AppTab: String { case library, new, search }

struct RootView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(LibraryStore.self) private var library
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
            await library.load()
            #if DEBUG
            if Demo.isOn { await Demo.fill(library); if let start = Demo.tab { tab = start } }
            #endif
        }
    }
}
