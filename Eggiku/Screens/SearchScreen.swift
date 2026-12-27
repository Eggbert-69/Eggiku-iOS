import EggikuSourceAPI
import SwiftUI

struct SearchScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @State private var text = ""
    @State private var results: [Series] = []
    @State private var searching = false
    @State private var problem: String?

    private var trimmed: String { text.trimmingCharacters(in: .whitespaces) }
    private var columns: Int { pose.kind == .folded ? 3 : 4 }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if trimmed.isEmpty { start } else { found }
            }
            .padding(.horizontal, pose.side).padding(.bottom, 100)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 12) {
                PageTitle(title: "Search", symbol: "line.3.horizontal", buttonTitle: "Settings", zoomID: "settings", action: actions.settings)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .semibold))
                    TextField("", text: $text, prompt: Text("All sources").foregroundStyle(palette.sub))
                        .submitLabel(.search).autocorrectionDisabled()
                        .accessibilityLabel("Search all sources")
                    if !text.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { text = "" }.labelStyle(.iconOnly).foregroundStyle(palette.sub)
                    }
                }
                .foregroundStyle(palette.ink).padding(.horizontal, 18).frame(minHeight: 48)
                .glassEffect(.regular.tint(palette.panel).interactive(), in: .capsule)
            }
            .padding(.horizontal, pose.side).padding(.bottom, 12).padding(.top, pose.insets.top > 20 ? 0 : 20 - pose.insets.top)
        }
        .task(id: trimmed) { await search() }
    }

    @ViewBuilder private var start: some View {
        let top = max(20, pose.insets.top) + 116
        VStack(spacing: 0) {
            SectionTitle(title: "Sources")
            // With the phone open, what doesn't fit above the crease carries on below it.
            let all = library.sources.all
            let space = max(0, pose.lowerStart + 4 - top - 33)
            let fits = pose.kind == .unfolded ? max(1, Int((space - 20) / 55)) : all.count
            Group26 {
                sourceRows(all.prefix(fits))
                if library.sources.all.isEmpty { SettingRow(title: "No sources yet") { EmptyView() } }
            }
            .frame(minHeight: all.count > fits ? space : nil, alignment: .top)
            if all.count > fits { Group26 { sourceRows(all.dropFirst(fits)) } }
        }
        .frame(minHeight: pose.kind == .unfolded ? max(0, pose.lowerStart + 4 - top) : nil, alignment: .top)
        if library.entries.count > 6 {
            VStack(spacing: 4) {
                SectionTitle(title: "More from your favorites")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 18) {
                    ForEach(library.entries.dropFirst(6).prefix(columns)) { CoverTile(entry: $0, place: "more") }
                }
            }
        }
    }

    private func sourceRows(_ sources: ArraySlice<any ComicSource>) -> some View {
        ForEach(Array(sources), id: \.id) { source in
            if source.id != sources.first?.id { RowLine() }
            SettingRow(title: "\(source.name)") { Text("\(library.entries.count { $0.series.sourceID == source.id }) in library") }
        }
    }

    @ViewBuilder private var found: some View {
        if let problem, results.isEmpty {
            ContentUnavailableView("Search didn't work", systemImage: "wifi.exclamationmark", description: Text(problem)).padding(.top, 60)
        } else if results.isEmpty {
            if searching { ProgressView().frame(maxWidth: .infinity).padding(.top, 80) } else { ContentUnavailableView.search(text: trimmed) }
        } else {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 18) {
                ForEach(results, id: \.key) { series in
                    let zoomID = "found-\(series.key.fileName)"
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
                    .buttonStyle(.plain)
                    .contextMenu { SeriesMenu(series: series, library: library, downloads: downloads) { actions.read(series, $0, zoomID) } }
                }
            }
        }
    }

    private func search() async {
        let query = trimmed
        guard !query.isEmpty else { results = []; problem = nil; return }
        searching = true
        defer { if query == trimmed { searching = false } }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        var all: [Series] = []
        var failure: String?
        for source in library.sources.all {
            do { all += try await source.search(SearchQuery(text: query), page: 1).items } catch { failure = error.plainMessage }
        }
        guard !Task.isCancelled else { return }
        withAnimation(Motion.quick) { results = all }
        problem = failure
    }
}
