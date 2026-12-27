import EggikuSourceAPI
import SwiftUI

enum LibraryOrder: String, CaseIterable { case recent = "Recent", title = "Title", unread = "Most unread" }

/// One slim card for what you're reading, then every cover.
struct LibraryScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @Environment(DownloadStore.self) private var downloads
    @State private var category = "Favorites"
    @AppStorage("library.order") private var order = LibraryOrder.recent
    @AppStorage("library.unread") private var unreadOnly = false
    @State private var position = ScrollPosition()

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
            if library.entries.isEmpty, library.loaded { empty } else { covers }
        }
        // The last series in a category may have been moved or removed.
        .onChange(of: library.categories) { _, all in if !all.contains(category) { category = "Favorites" } }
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

    /// Always an even number with the phone open, so the crease falls between covers when it's turned sideways.
    private var columns: [GridItem] {
        let count = switch pose.kind { case .folded: 3; case .unfolded: 4; case .landscape: 6 }
        return Array(repeating: GridItem(.flexible(), spacing: pose.kind == .folded ? 12 : 14), count: count)
    }

    private var covers: some View {
        ScrollView {
            VStack(spacing: 18) {
                if let hero = library.hero { resumeCard(hero) }
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(shown) { CoverTile(entry: $0, place: "grid") }
                }
                if library.loaded, unreadOnly, shown.isEmpty { Text("Nothing unread here").foregroundStyle(palette.sub).padding(.top, 30) }
            }
            .padding(.horizontal, pose.side).padding(.top, 4).padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollPosition($position)
        .refreshable { await library.refreshLibrary() }
        .topBar { title }
        #if DEBUG
        .task { if Demo.isScrolled { try? await Task.sleep(for: .seconds(1.5)); position.scrollTo(y: 420) } }
        #endif
    }

    private var title: some View {
        HStack(spacing: 14) {
            Menu {
                Picker("Category", selection: $category) { ForEach(library.categories, id: \.self) { Text($0) } }
                Picker("Sort", systemImage: "arrow.up.arrow.down", selection: $order) { ForEach(LibraryOrder.allCases, id: \.self) { Text($0.rawValue) } }.pickerStyle(.menu)
                Toggle("Unread only", systemImage: "circle", isOn: $unreadOnly)
            } label: {
                HStack(spacing: 6) {
                    Text(category).font(.system(size: pose.kind == .folded ? 30 : 36, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    Image(systemName: "chevron.down").font(.system(size: 15, weight: .bold))
                }
                .foregroundStyle(palette.ink).frame(minHeight: 44)
            }
            Spacer(minLength: 0)
            Text("\(library.entries.count { $0.categories.contains(category) }) series").font(.subheadline).foregroundStyle(palette.sub).fixedSize()
            GlassCircle(title: "Settings", symbol: "line.3.horizontal", action: actions.settings).zoomSource("settings", cornerRadius: 22)
        }
        .padding(.horizontal, pose.side).padding(.bottom, 8).padding(.top, pose.insets.top > 20 ? 0 : 20 - pose.insets.top)
    }

    private func resumeCard(_ entry: LibraryEntry) -> some View {
        HStack(spacing: 12) {
            Button { actions.open(entry.series, "hero") } label: {
                HStack(spacing: 14) {
                    CoverArt(url: entry.series.coverURL).frame(width: 50, height: 70).clipShape(.rect(cornerRadius: 10)).zoomSource("hero", cornerRadius: 10)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.series.title).font(.callout.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(1)
                        Text(subtitle(entry)).font(.footnote).foregroundStyle(palette.sub).lineLimit(1)
                        ProgressLine(value: entry.progress).padding(.top, 4)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if entry.nextLabel != nil, entry.left > 0 || inProgress(entry) != nil {
                Button { resume(entry) } label: {
                    Text("Resume").font(.subheadline.weight(.semibold)).foregroundStyle(palette.buttonInk)
                        .padding(.horizontal, 17).frame(minHeight: 44).background(palette.button, in: .capsule).contentShape(.rect)
                }
                .buttonStyle(.plain).accessibilityLabel("Resume \(entry.series.title)")
            }
        }
        .padding(.leading, 10).padding(.trailing, 13).padding(.vertical, 10)
        .background(palette.row, in: .rect(cornerRadius: 22))
        .contextMenu { SeriesMenu(series: entry.series, library: library, downloads: downloads) }
    }

    /// The page you stopped on, if you're partway through a chapter.
    private func inProgress(_ entry: LibraryEntry) -> (chapter: Chapter, mark: ReadMark)? {
        guard let record = library.records[entry.id], let next = record.next, let mark = record.marks[next.id], mark.isStarted, !mark.finished else { return nil }
        return (next, mark)
    }

    private func subtitle(_ entry: LibraryEntry) -> String {
        if let (chapter, mark) = inProgress(entry) { return "\(chapter.label), page \(mark.page + 1)" }
        guard let next = entry.nextLabel else { return "No chapters to read here" }
        return entry.left == 0 ? "All caught up" : "\(next) next, \(entry.left) unread"
    }

    private func resume(_ entry: LibraryEntry) {
        Task {
            if let chapter = await library.record(for: entry.series).next { actions.read(entry.series, chapter, "hero") }
        }
    }
}
