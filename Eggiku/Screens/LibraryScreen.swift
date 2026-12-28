import EggikuSourceAPI
import SwiftUI

enum LibraryOrder: String, CaseIterable { case recent = "Recent", title = "Title", unread = "Most unread", quickest = "Quickest to catch up", added = "Date added" }

/// Your categories along the top, one slim card for what you're reading, then every cover.
struct LibraryScreen: View {
    private enum Sheet: Identifiable {
        case categories, choose(Set<SeriesKey>)
        var id: Int { if case .categories = self { 0 } else { 1 } }
    }

    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @Environment(DownloadStore.self) private var downloads
    /// Empty means All. Kept, so Library opens where you left it.
    @AppStorage("library.category") private var showing = ""
    @AppStorage("library.order") private var order = LibraryOrder.recent
    @AppStorage("library.unread") private var unreadOnly = false
    @State private var position = ScrollPosition()
    @State private var sheet: Sheet?
    /// The covers picked, or nil when you're not selecting.
    @State private var picked: Set<SeriesKey>?
    @State private var removes = false
    /// What you're looking for, or nil when search is closed.
    @State private var query: String?
    @FocusState private var types: Bool

    private var category: String? { library.categories.contains(showing) ? showing : nil }

    /// Everything in the category that's open.
    private var inside: [LibraryEntry] {
        guard let category else { return library.entries }
        return library.entries.filter { $0.categories.contains(category) }
    }

    /// What the card shows: the last thing you read in this category.
    private var current: LibraryEntry? {
        guard picked == nil, query == nil else { return nil }
        return inside.filter { $0.lastReadAt != nil }.max { $0.lastReadAt! < $1.lastReadAt! }
    }

    private func shown(without card: SeriesKey?) -> [LibraryEntry] {
        let list: [LibraryEntry]
        if let query {
            // Search looks through everything, whatever category is open.
            let text = query.trimmingCharacters(in: .whitespaces)
            list = text.isEmpty ? library.entries : library.entries.filter { entry in
                entry.series.title.localizedStandardContains(text) || entry.series.authors.contains { $0.localizedStandardContains(text) }
            }
        } else {
            list = inside.filter { $0.id != card && (!unreadOnly || $0.left > 0) }
        }
        let pace = order == .quickest ? library.secondsPerChapter() : nil
        return list.sorted { a, b in
            switch order {
            case .title: a.series.title.localizedStandardCompare(b.series.title) == .orderedAscending
            case .added: a.addedAt > b.addedAt
            // Ones you've finished go last.
            case .quickest where (a.left > 0) != (b.left > 0): a.left > 0
            case .quickest where a.left > 0: library.catchUp(a, usual: pace) < library.catchUp(b, usual: pace)
            case .unread where a.left != b.left: a.left > b.left
            default: (a.lastReadAt ?? a.addedAt) > (b.lastReadAt ?? b.addedAt)
            }
        }
    }

    var body: some View {
        Group {
            if library.entries.isEmpty, library.loaded { empty } else { covers }
        }
        .onChange(of: showing) { position.scrollTo(edge: .top) }
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .categories: CategoriesScreen()
                case .choose(let keys): CategoryChoiceScreen(keys: keys) { withAnimation(Motion.quick) { picked = nil } }
                }
            }
            .modifier(Themed())
        }
        .alert("Remove \(picked?.count ?? 0) series from your library?", isPresented: $removes) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                let keys = picked ?? []
                withAnimation(Motion.quick) { picked = nil }
                Task { await library.remove(keys) }
            }
        }
        #if DEBUG
        .task {
            guard let screen = Demo.screen, ["select", "search", "categories", "sort"].contains(screen) else { return }
            try? await Task.sleep(for: .seconds(1.5))
            switch screen {
            case "select": picked = Set(library.entries.dropFirst(1).prefix(3).map(\.id))
            case "search": query = "a"
            case "categories": sheet = .categories
            default: sheet = .choose(Set(library.entries.prefix(3).map(\.id)))
            }
        }
        #endif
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
        let card = current
        let shown = shown(without: card?.id)
        return ScrollView {
            VStack(spacing: 18) {
                if let card { resumeCard(card) }
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(shown) { tile($0) }
                }
                if library.loaded, shown.isEmpty, let message = emptyMessage(card) {
                    Text(message).font(.callout).foregroundStyle(palette.sub).multilineTextAlignment(.center).padding(.top, 30)
                }
            }
            .padding(.horizontal, pose.side).padding(.top, 4).padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .scrollPosition($position)
        .refreshable { await library.refreshLibrary(in: category) }
        .topBar { header(shown) }
        .safeAreaInset(edge: .bottom, spacing: 0) { if let picked { selectionBar(picked) } }
        #if DEBUG
        .task { if Demo.isScrolled { try? await Task.sleep(for: .seconds(1.5)); position.scrollTo(y: 420) } }
        #endif
    }

    private func emptyMessage(_ card: LibraryEntry?) -> String? {
        if query != nil { return "Nothing in your library matches" }
        if unreadOnly { return card == nil ? "Nothing unread here" : "Nothing else unread here" }
        return card == nil ? "Nothing in \(category ?? "All") yet.\nPress and hold a cover to add it." : nil
    }

    @ViewBuilder private func tile(_ entry: LibraryEntry) -> some View {
        if let picked {
            let isPicked = picked.contains(entry.id)
            Button {
                withAnimation(Motion.quick) { if isPicked { self.picked?.remove(entry.id) } else { self.picked?.insert(entry.id) } }
            } label: {
                CoverTile(entry: entry, place: "grid").allowsHitTesting(false)
                    .opacity(isPicked ? 1 : 0.6)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: isPicked ? "checkmark.circle.fill" : "circle").font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(isPicked ? palette.buttonInk : .white, isPicked ? palette.button : .white)
                            .shadow(color: .black.opacity(0.5), radius: 3).padding(7)
                    }
            }
            .buttonStyle(.tapOnly)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.series.title)
            .accessibilityAddTraits(isPicked ? [.isButton, .isSelected] : .isButton)
        } else {
            CoverTile(entry: entry, place: "grid")
        }
    }

    // MARK: The top

    private func header(_ shown: [LibraryEntry]) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if let picked {
                    heading(picked.isEmpty ? "Select series" : "\(picked.count) selected")
                    Spacer(minLength: 0)
                    let all = Set(shown.map(\.id))
                    Button(all.isSubset(of: picked) ? "Select none" : "Select all") {
                        self.picked = all.isSubset(of: picked) ? picked.subtracting(all) : picked.union(all)
                    }
                    .font(.callout.weight(.semibold)).foregroundStyle(palette.ink).buttonStyle(.plain).frame(minHeight: 44).fixedSize()
                    GlassCircle(title: "Stop selecting", symbol: "xmark") { withAnimation(Motion.quick) { self.picked = nil } }
                } else {
                    heading("Library")
                    Spacer(minLength: 0)
                    GlassCircle(title: query == nil ? "Search your library" : "Close search", symbol: query == nil ? "magnifyingglass" : "xmark") {
                        withAnimation(Motion.quick) { query = query == nil ? "" : nil }
                        types = query != nil
                    }
                    options
                    GlassCircle(title: "Settings", symbol: "line.3.horizontal", action: actions.settings).zoomSource("settings", cornerRadius: 22)
                }
            }
            .padding(.horizontal, pose.side)
            if query != nil { searchField } else if library.categories.count > 1 { chips }
        }
        .padding(.bottom, 8).padding(.top, pose.insets.top > 20 ? 0 : 20 - pose.insets.top)
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.system(size: pose.kind == .folded ? 30 : 36, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
            .foregroundStyle(palette.ink).frame(minHeight: 44).accessibilityAddTraits(.isHeader)
    }

    private var options: some View {
        Menu {
            Picker("Sort", selection: $order) { ForEach(LibraryOrder.allCases, id: \.self) { Text($0.rawValue) } }
            Toggle("Unread only", systemImage: "circle", isOn: $unreadOnly)
            Section {
                Button("Select series", systemImage: "checkmark.circle") { withAnimation(Motion.quick) { picked = [] } }
                Button("Edit categories", systemImage: "folder") { sheet = .categories }
            }
        } label: {
            Label("Sort and filter", systemImage: "line.3.horizontal.decrease").labelStyle(.iconOnly)
                .font(.system(size: 18, weight: .semibold))
                // Filled in while something is hidden, so missing covers aren't a mystery.
                .foregroundStyle(unreadOnly ? palette.buttonInk : palette.ink)
                .frame(width: 44, height: 44).contentShape(.circle)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(unreadOnly ? palette.button : palette.panel).interactive(), in: .circle)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(palette.sub).accessibilityHidden(true)
            TextField("Title or author", text: Binding(get: { query ?? "" }, set: { if query != nil { query = $0 } }))
                .focused($types).autocorrectionDisabled().submitLabel(.search).foregroundStyle(palette.ink)
        }
        .padding(.horizontal, 16).frame(minHeight: 44).background(palette.row, in: .capsule)
        .padding(.horizontal, pose.side)
    }

    private var chips: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    chip("All", library.entries.count, isOn: category == nil) { showing = "" }.id("")
                    ForEach(library.categories, id: \.self) { name in
                        chip(name, library.entries.count { $0.categories.contains(name) }, isOn: category == name) { showing = name }
                            .contextMenu { Button("Edit categories", systemImage: "folder") { sheet = .categories } }
                            .id(name)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, pose.side, for: .scrollContent)
            .onChange(of: category, initial: true) { withAnimation(Motion.quick) { reader.scrollTo(category ?? "", anchor: .center) } }
        }
        .sensoryFeedback(.selection, trigger: showing)
    }

    private func chip(_ name: String, _ count: Int, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(name).fontWeight(.semibold)
                Text(count, format: .number).opacity(0.7).monospacedDigit()
            }
            .font(.subheadline).lineLimit(1)
            .foregroundStyle(isOn ? palette.buttonInk : palette.ink)
            .padding(.horizontal, 15).frame(minHeight: 36)
            .background(isOn ? palette.button : palette.row, in: .capsule)
            // A full-size target without a taller row.
            .padding(.vertical, 4).contentShape(.rect)
        }
        .buttonStyle(.tapOnly)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), \(count) series")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Selecting

    private func selectionBar(_ picked: Set<SeriesKey>) -> some View {
        HStack(spacing: 10) {
            Button { sheet = .choose(picked) } label: { Label("Categories", systemImage: "folder").frame(maxWidth: .infinity) }
                .buttonStyle(SolidButtonStyle())
            GlassCircle(title: "Remove from library", symbol: "trash", size: 48) { removes = true }
        }
        .disabled(picked.isEmpty)
        .frame(maxWidth: 440)
        .padding(.horizontal, pose.side).padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background { palette.background.opacity(0.96).ignoresSafeArea(edges: .bottom) }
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
        // Each category has its own card, so its page number may not be loaded yet.
        .task(id: entry.id) { await library.record(for: entry.series) }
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
