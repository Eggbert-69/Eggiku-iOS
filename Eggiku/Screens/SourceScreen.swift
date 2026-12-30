import EggikuSourceAPI
import SwiftUI

enum Shelf: String, CaseIterable { case popular = "Popular", latest = "Latest" }

/// What one source has: its most followed series, or the ones updated last.
struct SourceScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    var sourceID: String
    @State private var shelf: Shelf
    @State private var items: [Series] = []
    @State private var page = 0
    @State private var hasMore = true
    @State private var isLoading = false
    @State private var problem: String?

    init(sourceID: String, shelf: Shelf) {
        self.sourceID = sourceID
        _shelf = State(initialValue: shelf)
    }

    private var columns: Int { pose.kind == .folded ? 3 : 4 }

    var body: some View {
        ScrollView {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 18) {
                ForEach(items, id: \.key) { series in
                    SeriesTile(series: series, place: "source")
                        .onAppear { if series.key == items.last?.key, problem == nil { Task { await more(shelf) } } }
                }
            }
            .padding(.horizontal, pose.side).padding(.top, 8)
            ending.frame(maxWidth: .infinity).padding(.top, items.isEmpty ? 80 : 24).padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .scrollsSmoothly()
        .navigationTitle(library.sources.source(sourceID)?.name ?? "Source").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu(shelf.rawValue, systemImage: "line.3.horizontal.decrease") {
                    Picker("Show", selection: $shelf) { ForEach(Shelf.allCases, id: \.self) { Text($0.rawValue) } }
                }
            }
        }
        .task(id: shelf) {
            // Coming back to this screen keeps what was already there.
            guard shown != shelf else { return }
            (items, page, hasMore, isLoading, problem) = ([], 0, true, false, nil)
            shown = shelf
            await more(shelf)
        }
    }

    @State private var shown: Shelf?

    @ViewBuilder private var ending: some View {
        if let problem {
            ContentUnavailableView {
                Label("Couldn't load more", systemImage: "wifi.exclamationmark")
            } description: { Text(problem) } actions: { Button("Try again") { Task { await more(shelf) } }.buttonStyle(.glass) }
        } else if isLoading {
            ProgressView()
        } else if items.isEmpty, shown != nil {
            Text("Nothing here yet").foregroundStyle(palette.sub)
        }
    }

    private func more(_ wanted: Shelf) async {
        guard !isLoading, hasMore else { return }
        guard let source = library.sources.source(sourceID) else { problem = "This source isn't connected."; return }
        isLoading = true
        problem = nil
        do {
            let next = page + 1
            let found = try await wanted == .popular ? source.popular(page: next) : source.latest(page: next)
            // You may have switched lists while this was loading.
            guard wanted == shown else { return }
            // Lists shift between pages, so the same series can come twice.
            var seen = Set(items.map(\.key))
            items += found.items.filter { seen.insert($0.key).inserted }
            (page, hasMore) = (next, found.hasMore)
        } catch {
            guard wanted == shown else { return }
            // Stopped because you left, so it starts again when you come back.
            if Task.isCancelled || error is CancellationError { if items.isEmpty { shown = nil } } else { problem = error.plainMessage }
        }
        isLoading = false
    }
}

/// A series you may not have yet. A tick shows the ones you do.
struct SeriesTile: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.palette) private var palette
    @Environment(\.actions) private var actions
    var series: Series
    var place: String

    var body: some View {
        let zoomID = "\(place)-\(series.key.fileName)"
        Button { actions.open(series, zoomID) } label: {
            VStack(alignment: .leading, spacing: 7) {
                CoverArt(url: series.coverURL).aspectRatio(0.71, contentMode: .fit).clipShape(.rect(cornerRadius: 13))
                    .overlay(alignment: .topTrailing) {
                        if library.contains(series.key) {
                            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.7))
                                .font(.title3).padding(7).accessibilityLabel("In your library")
                        }
                    }
                    .zoomSource(zoomID, cornerRadius: 13)
                Text(series.title).font(.footnote.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(2, reservesSpace: true)
            }
        }
        .buttonStyle(.tapOnly)
        .contextMenu { SeriesMenu(series: series, library: library, downloads: downloads) { actions.read(series, $0, zoomID) } }
    }
}
