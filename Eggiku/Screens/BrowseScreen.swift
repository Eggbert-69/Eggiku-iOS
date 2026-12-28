import EggikuSourceAPI
import EggikuSuwayomi
import SwiftUI

/// Your sources, what's popular and new on the main one, and a search across all of them.
struct BrowseScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @State private var text = ""
    @State private var results: [String: [Series]] = [:]
    @State private var searching = false
    @State private var failures: [String: String] = [:]
    @State private var popular: [Series] = []
    @State private var latest: [Series] = []
    @State private var shelfProblem: String?
    @State private var loadsShelves = false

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
        .topBar {
            VStack(spacing: 12) {
                PageTitle(title: "Browse", symbol: "line.3.horizontal", buttonTitle: "Settings", zoomID: "settings", action: actions.settings)
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 17, weight: .semibold))
                    TextField("", text: $text, prompt: Text("Search all sources").foregroundStyle(palette.sub))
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
        .task { if popular.isEmpty { await loadShelves() } }
        .refreshable { if trimmed.isEmpty { await loadShelves() } else { await search() } }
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
        shelves
    }

    private func displayName(_ source: any ComicSource) -> String {
        source.id.hasPrefix(SuwayomiSource.prefix) ? source.name + " (server)" : source.name
    }

    private func sourceRows(_ sources: ArraySlice<any ComicSource>) -> some View {
        ForEach(Array(sources), id: \.id) { source in
            if source.id != sources.first?.id { RowLine() }
            Button { actions.browse(source.id, .popular) } label: {
                SettingRow(title: "\(displayName(source))") {
                    Text("\(library.entries.count { $0.series.sourceID == source.id }) in library")
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                }
                .contentShape(.rect)
            }
            .buttonStyle(.tapOnly)
        }
    }

    @ViewBuilder private var found: some View {
        if searching { ProgressView().frame(maxWidth: .infinity) }
        if !searching && results.isEmpty && failures.isEmpty { ContentUnavailableView.search(text: trimmed) }
        ForEach(library.sources.all, id: \.id) { source in
            if let items = results[source.id], !items.isEmpty {
                SectionTitle(title: "\(displayName(source))")
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 18) {
                    ForEach(items, id: \.key) { SeriesTile(series: $0, place: "found") }
                }
            }
        }
        ForEach(library.sources.all, id: \.id) { source in
            if let message = failures[source.id] {
                Text("\(displayName(source)) — \(message)").font(.footnote).foregroundStyle(palette.sub)
            }
        }
    }

    /// The first source that's online. Your own files have no popular list.
    private var main: (any ComicSource)? { library.sources.all.first { $0.id != LocalSource.sourceID } }

    @ViewBuilder private var shelves: some View {
        if let main {
            if !popular.isEmpty { row("Popular on \(main.name)", popular, .popular, main.id) }
            if !latest.isEmpty { row("Just updated", latest, .latest, main.id) }
            if popular.isEmpty, latest.isEmpty {
                if let shelfProblem {
                    ContentUnavailableView {
                        Label("Couldn't reach \(main.name)", systemImage: "wifi.exclamationmark")
                    } description: { Text(shelfProblem) } actions: { Button("Try again") { Task { await loadShelves() } }.buttonStyle(.glass) }
                } else if loadsShelves { ProgressView().frame(maxWidth: .infinity).padding(.top, 40) }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ items: [Series], _ shelf: Shelf, _ source: String) -> some View {
        VStack(spacing: 4) {
            SectionTitle(title: title) {
                Button("See all") { actions.browse(source, shelf) }.buttonStyle(.plain).padding(12).contentShape(.rect).padding(-12)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: columns), spacing: 18) {
                ForEach(items.prefix(columns), id: \.key) { SeriesTile(series: $0, place: "shelf-\(shelf.rawValue)") }
            }
        }
    }

    private func loadShelves() async {
        guard let main, !loadsShelves else { return }
        loadsShelves = true
        defer { loadsShelves = false }
        do {
            let found = try await main.popular(page: 1).items
            let recent = try await main.latest(page: 1).items
            withAnimation(Motion.quick) { (popular, latest, shelfProblem) = (found, recent, nil) }
        } catch { if !Task.isCancelled { shelfProblem = error.plainMessage } }
    }

    private func search() async {
        let query = trimmed
        results = [:]
        failures = [:]
        searching = !query.isEmpty
        guard !query.isEmpty else { return }
        defer { if query == trimmed && !Task.isCancelled { searching = false } }
        do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        // Show fast catalogs immediately, even when another provider is blocked.
        await withTaskGroup(of: (String, [Series], SourceError?).self) { group in
            for source in library.sources.all {
                group.addTask {
                    do {
                        let page = try await source.search(SearchQuery(text: query), page: 1)
                        return (source.id, page.items, nil)
                    } catch {
                        return (source.id, [], (error as? SourceError) ?? .serverUnavailable)
                    }
                }
            }
            for await (id, items, failure) in group {
                guard !Task.isCancelled, query == trimmed else { group.cancelAll(); return }
                if let failure { failures[id] = failure.plainMessage }
                if !items.isEmpty { results[id] = items }
            }
        }
    }
}
