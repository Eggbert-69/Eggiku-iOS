import EggikuSourceAPI
import SwiftUI

/// Two halves: what you're reading, then everything else. The crease falls between them.
enum LibraryOrder: String, CaseIterable { case recent = "Recent", title = "Title", unread = "Most unread" }

struct LibraryScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @Environment(DownloadStore.self) private var downloads
    @State private var category = "Favorites"
    @AppStorage("library.order") private var order = LibraryOrder.recent
    @AppStorage("library.unread") private var unreadOnly = false

    private var shown: [LibraryEntry] {
        library.entries
            .filter { $0.categories.contains(category) && $0.id != library.hero?.id && (!unreadOnly || $0.left > 0) }
            .sorted { a, b in
                switch order {
                case .title: a.series.title.localizedStandardCompare(b.series.title) == .orderedAscending
                case .unread where a.left != b.left: a.left > b.left
                default: (a.lastReadAt ?? a.addedAt) > (b.lastReadAt ?? b.addedAt)
                }
            }
    }

    var body: some View {
        Group {
            if library.entries.isEmpty, library.loaded {
                empty
            } else {
                let layout = pose.kind == .landscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
                layout {
                    if let hero = library.hero { heroHalf(hero) }
                    shelf
                }
            }
        }
        // The last series in a category may have been moved or removed.
        .onChange(of: library.categories) { _, all in if !all.contains(category) { category = "Favorites" } }
        .ignoresSafeArea()
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No series yet", systemImage: "books.vertical")
        } description: {
            Text("Find something in Browse and add it to your library.")
        } actions: {
            Button("Settings", action: actions.settings).buttonStyle(.glass)
        }
        .foregroundStyle(palette.ink, palette.sub)
    }

    private func heroHalf(_ entry: LibraryEntry) -> some View {
        CoverArt(url: entry.series.coverURL, alignment: .top)
            .contentShape(.rect)
            .onTapGesture { actions.open(entry.series, "hero") }
            .accessibilityHidden(false)
            .accessibilityElement()
            .accessibilityLabel("Open \(entry.series.title)")
            .accessibilityAddTraits(.isButton)
            .contextMenu { SeriesMenu(series: entry.series, library: library, downloads: downloads) }
            .zoomSource("hero", cornerRadius: 0)
            .overlay(alignment: .bottom) { heroCard(entry) }
            .overlay(alignment: .topTrailing) {
                if pose.kind == .folded { settingsButton.padding(.trailing, 16).padding(.top, max(16, pose.insets.top)) }
            }
            .frame(width: pose.kind == .landscape ? pose.crease.midX : nil,
                   height: pose.kind == .landscape ? nil : pose.crease.midY)
    }

    private func heroCard(_ entry: LibraryEntry) -> some View {
        let inset: CGFloat = pose.kind == .landscape ? 20 : pose.kind == .folded ? 12 : 18
        let stacked = pose.kind == .landscape
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14)) : AnyLayout(HStackLayout(spacing: 24))
        return layout {
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.series.title).font(.system(size: pose.kind == .folded ? 24 : 28, weight: .bold)).lineLimit(1).minimumScaleFactor(0.7)
                        .foregroundStyle(palette.ink)
                    Text(subtitle(entry)).font(.subheadline).foregroundStyle(palette.sub).lineLimit(1).minimumScaleFactor(0.8)
                }
                ProgressLine(value: entry.progress)
            }
            Button { resume(entry) } label: { Text("Resume").frame(maxWidth: stacked ? .infinity : nil) }
                .buttonStyle(SolidButtonStyle())
                .disabled(entry.nextLabel == nil)
        }
        .padding(.vertical, 16).padding(.leading, 22).padding(.trailing, stacked ? 22 : 18)
        .glassEffect(.regular.tint(palette.panel), in: .rect(cornerRadius: 32))
        .padding(.horizontal, inset).padding(.bottom, max(inset - 2, stacked ? pose.insets.bottom : 0))
    }

    private func subtitle(_ entry: LibraryEntry) -> String {
        guard let next = entry.nextLabel else { return "No chapters yet" }
        return entry.left == 0 ? "All caught up" : "\(next) next, \(entry.left) unread"
    }

    private func resume(_ entry: LibraryEntry) {
        Task {
            if let chapter = await library.record(for: entry.series).next { actions.read(entry.series, chapter, "hero") }
        }
    }

    private var settingsButton: some View {
        GlassCircle(title: "Settings", symbol: "line.3.horizontal", action: actions.settings).zoomSource("settings", cornerRadius: 22)
    }

    private var shelf: some View {
        let columns = pose.kind == .unfolded ? 4 : 3
        let gap: CGFloat = pose.kind == .folded ? 12 : 14
        return ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: gap), count: columns), spacing: 18) {
                ForEach(shown) { CoverTile(entry: $0, place: "grid") }
            }
            .padding(.horizontal, pose.side).padding(.top, pose.kind == .folded ? 4 : 8).padding(.bottom, 100)
        }
        .scrollIndicators(.hidden)
        .refreshable { await library.refreshLibrary() }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack {
                Menu {
                    Picker("Category", selection: $category) { ForEach(library.categories, id: \.self) { Text($0) } }
                    Picker("Sort", systemImage: "arrow.up.arrow.down", selection: $order) { ForEach(LibraryOrder.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.menu)
                    Toggle("Unread only", systemImage: "circle", isOn: $unreadOnly)
                } label: {
                    HStack(spacing: 6) {
                        Text(category).font(.system(size: pose.kind == .folded ? 24 : 30, weight: .bold))
                        Image(systemName: "chevron.down").font(.system(size: 15, weight: .bold))
                    }
                    .foregroundStyle(palette.ink).frame(minHeight: 44)
                }
                Spacer()
                if pose.kind == .folded {
                    Text("\(library.entries.count { $0.categories.contains(category) }) series").font(.subheadline).foregroundStyle(palette.sub)
                } else { settingsButton }
            }
            .padding(.horizontal, pose.side)
            .padding(.top, pose.kind == .landscape ? max(16, pose.insets.top) : pose.kind == .folded ? 4 : 16)
        }
    }
}
