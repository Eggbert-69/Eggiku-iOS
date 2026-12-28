import EggikuSourceAPI
import SwiftUI

struct SeriesRoute: Hashable {
    var series: Series
    var zoomID: String
}

/// Screens that open inside a tab.
enum Route: Hashable {
    case series(SeriesRoute)
    case source(String, Shelf)
}

struct ReaderRoute: Identifiable, Hashable {
    var series: Series
    var chapter: Chapter
    var zoomID: String
    var id: String { "\(series.sourceID)/\(chapter.id)" }
}

struct ScreenActions {
    var open: (Series, String) -> Void = { _, _ in }
    var read: (Series, Chapter, String) -> Void = { _, _, _ in }
    var settings: () -> Void = {}
    var browse: (String, Shelf) -> Void = { _, _ in }
    /// For a tab that opens something over itself.
    var hideTabs: (Bool) -> Void = { _ in }
}

extension EnvironmentValues {
    @Entry var actions = ScreenActions()
    @Entry var zoomSpace: Namespace.ID?
}

extension View {
    /// Marks where a cover grows from, and returns to.
    func zoomSource(_ id: String, cornerRadius: CGFloat) -> some View {
        modifier(ZoomSource(id: id, cornerRadius: cornerRadius))
    }
}

private struct ZoomSource: ViewModifier {
    @Environment(\.zoomSpace) private var space
    var id: String
    var cornerRadius: CGFloat

    func body(content: Content) -> some View {
        if let space {
            content.matchedTransitionSource(id: id, in: space) { $0.clipShape(.rect(cornerRadius: cornerRadius)) }
        } else {
            content
        }
    }
}

/// One tab: its screens, the reader and settings.
struct ScreenStack<Content: View>: View {
    @Environment(AppSettings.self) private var settings
    @Namespace private var space
    @State private var path: [Route] = []
    @State private var reader: ReaderRoute?
    @State private var showsSettings = false
    @State private var hidesTabs = false
    @ViewBuilder var content: Content

    private var actions: ScreenActions {
        ScreenActions(
            open: { path.append(.series(SeriesRoute(series: $0, zoomID: $1))) },
            read: { reader = ReaderRoute(series: $0, chapter: $1, zoomID: $2) },
            settings: { showsSettings = true },
            browse: { path.append(.source($0, $1)) },
            hideTabs: { hidesTabs = $0 })
    }

    var body: some View {
        NavigationStack(path: $path) {
            PoseReader { content }
                .background { Backdrop() }
                .toolbarVisibility(.hidden, for: .navigationBar)
                // Follows the path, so the tab bar starts back as soon as the return begins.
                .toolbarVisibility(path.isEmpty && !hidesTabs ? .visible : .hidden, for: .tabBar)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .series(let route):
                        PoseReader { SeriesScreen(series: route.series) }
                            .background { Backdrop() }
                            .navigationTransition(.zoom(sourceID: route.zoomID, in: space))
                            .toolbarVisibility(.hidden, for: .tabBar)
                    case .source(let id, let shelf):
                        PoseReader { SourceScreen(sourceID: id, shelf: shelf) }
                            .background { Backdrop() }
                            .toolbarVisibility(.hidden, for: .tabBar)
                    }
                }
        }
        .environment(\.actions, actions)
        .environment(\.zoomSpace, space)
        .fullScreenCover(item: $reader) { route in
            PoseReader { ReaderScreen(series: route.series, chapter: route.chapter) }
                .navigationTransition(.zoom(sourceID: route.zoomID, in: space))
                .modifier(Themed())
        }
        .fullScreenCover(isPresented: $showsSettings) {
            PoseReader { SettingsScreen() }
                .background { Backdrop() }
                .navigationTransition(.zoom(sourceID: "settings", in: space))
                .modifier(Themed())
        }
        #if DEBUG
        .task { await Demo.follow(path: $path, reader: $reader, settings: $showsSettings) }
        #endif
    }
}

/// Presented screens start a new environment, so the glass color is set again.
struct Themed: ViewModifier {
    @Environment(AppSettings.self) private var settings
    func body(content: Content) -> some View {
        content
            // Keeps the clock along the top on the outer display, so nothing loses width.
            .toolbarVerticalBehavior(.disabled)
            .tint(settings.glass.palette.ink)
            .environment(\.palette, settings.glass.palette)
            .preferredColorScheme(settings.glass.scheme)
            .animation(Motion.soft, value: settings.glass)
    }
}
