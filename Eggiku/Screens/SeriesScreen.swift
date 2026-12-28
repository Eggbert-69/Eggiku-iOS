import EggikuSourceAPI
import EggikuSuwayomi
import SwiftUI

enum ChapterOrder: String, CaseIterable {
    case newest = "Newest first", oldest = "Oldest first", newestRead = "Latest read first"
}

/// For a series page that opens over the History tab rather than being pushed.
struct InlinePage {
    var back: () -> Void
    /// The cover is on its way here, so the page leaves room for it but doesn't draw it.
    var coverIsFlying = false
    var cover: (CGRect) -> Void
    static let space = "history"
}

struct SeriesScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @Environment(\.colorScheme) private var scheme
    var series: Series
    var inline: InlinePage?
    @AppStorage("chapters.sort") private var order = ChapterOrder.newest
    @State private var namesCategory = false
    @State private var categoryName = ""
    @State private var unreadOnly = false
    @State private var savedOnly = false
    @State private var earlier: [Chapter] = []
    @State private var loading = false
    @State private var problem: String?
    @State private var showsAbout = false
    /// The height of what scrolls before the first chapter.
    @State private var above: CGFloat = 0

    private var record: SeriesRecord { library.records[series.key] ?? SeriesRecord() }

    var body: some View {
        let record = record
        let readable = record.readable
        let time = library.summary(series.key)
        // One layout that rearranges, so folding keeps the same list and your place in it.
        let layout = pose.kind == .landscape ? AnyLayout(HStackLayout(alignment: .top, spacing: pose.crease.width)) : AnyLayout(VStackLayout(spacing: pose.kind == .unfolded ? pose.crease.height + 8 : 0))
        layout {
            if pose.kind != .folded {
                summary(record, readable, time)
                    .frame(width: pose.kind == .landscape ? pose.crease.minX : nil, height: pose.kind == .landscape ? pose.size.height : pose.crease.minY, alignment: .top)
                    .background { backdrop }.clipped()
            }
            chapterList(record, readable, time)
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) { if let inline { controls(inline) } }
        .toolbar { if inline == nil { ToolbarItem(placement: .topBarTrailing) { Menu("More", systemImage: "ellipsis") { more } } } }
        .sheet(isPresented: $showsAbout) { AboutScreen(series: series).modifier(Themed()) }
        #if DEBUG
        .task { if Demo.screen == "about" { try? await Task.sleep(for: .seconds(1)); showsAbout = true } }
        #endif
        .alert("New category", isPresented: $namesCategory) {
            TextField("Name", text: $categoryName)
            Button("Cancel", role: .cancel) { categoryName = "" }
            Button("Add") { let name = categoryName; categoryName = ""; Task { await library.setCategory(name, true, key: series.key) } }
        }
        .alert("Mark \(earlier.count) earlier chapters as read?", isPresented: Binding(get: { !earlier.isEmpty }, set: { if !$0 { earlier = [] } })) {
            Button("Cancel", role: .cancel) {}
            Button("Mark as read") { let list = earlier; Task { await library.setRead(true, list, series: series) } }
        }
        .task {
            await library.prepare(series)
            await refresh()
        }
    }

    private func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do { try await library.refresh(series); problem = nil } catch is CancellationError {} catch { problem = error.plainMessage }
    }

    @ViewBuilder private var more: some View {
        SeriesMenu(series: series, library: library, downloads: downloads)
        if library.contains(series.key) { Button("New category", systemImage: "folder.badge.plus") { namesCategory = true } }
        if let url = series.webURL { Link(destination: url) { Label("Open website", systemImage: "safari") } }
    }

    private func controls(_ inline: InlinePage) -> some View {
        HStack {
            GlassCircle(title: "Back", symbol: "chevron.left", action: inline.back)
            Spacer()
            Menu { more } label: {
                Label("More", systemImage: "ellipsis").labelStyle(.iconOnly).font(.system(size: 18, weight: .semibold)).foregroundStyle(palette.ink)
                    .frame(width: 44, height: 44).contentShape(.circle)
            }
            .buttonStyle(.plain).glassEffect(.regular.tint(palette.panel).interactive(), in: .circle)
        }
        .padding(.horizontal, pose.side).padding(.top, max(0, 20 - pose.insets.top))
    }

    /// Where the cover starts, below the buttons.
    private var top: CGFloat { inline == nil ? max(76, pose.insets.top + 12) : max(20, pose.insets.top) + 56 }

    private func summary(_ record: SeriesRecord, _ readable: [Chapter], _ time: ReadingSummary) -> some View {
        let folded = pose.kind == .folded
        let read = readable.count { record.marks[$0.id]?.finished == true }
        let light = scheme == .light
        let sub = light ? palette.ink.opacity(0.85) : palette.sub
        // With the phone open, everything here ends above the crease.
        let tall = folded ? 176 : min(250, max(150, pose.kind == .unfolded ? pose.crease.minY - top - 16 - 58 - 18 : 250))
        let cover = folded ? CGSize(width: 122, height: 176) : CGSize(width: tall * 174 / 250, height: tall)
        let length = series.title.count
        let size: CGFloat = folded ? (length > 24 ? 20 : length > 14 ? 23 : 30) : pose.kind == .landscape ? (length > 14 ? 24 : 30) : (length > 24 ? 27 : length > 14 ? 31 : 40)
        return VStack(spacing: 16) {
            HStack(alignment: .top, spacing: folded ? 18 : 26) {
                CoverArt(url: series.coverURL)
                    .frame(width: cover.width, height: cover.height)
                    .clipShape(.rect(cornerRadius: 18))
                    .zoomSource("series-cover", cornerRadius: 18)
                    .shadow(color: .black.opacity(0.45), radius: 13, y: 12)
                    .opacity(inline?.coverIsFlying == true ? 0 : 1)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(InlinePage.space)) } action: { inline?.cover($0) }
                VStack(alignment: .leading, spacing: 11) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(series.title).font(.system(size: size, weight: .bold)).tracking(-0.03 * size)
                            .lineLimit(3).minimumScaleFactor(0.6).foregroundStyle(palette.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text(details).font(.system(size: 15)).foregroundStyle(palette.ink).lineLimit(2).minimumScaleFactor(0.8)
                    }
                    StarRow(rating: library.rating(series.key)) { stars in Task { await library.rate(stars, series.key) } }
                    VStack(spacing: 6) {
                        ProgressLine(value: readable.isEmpty ? 0 : Double(read) / Double(readable.count))
                        HStack {
                            Text("\(read) of \(readable.count) read").font(.system(size: 14)).foregroundStyle(palette.ink)
                            Spacer(minLength: 8)
                            Button { showsAbout = true } label: {
                                Text("About").font(.system(size: 14, weight: .semibold)).foregroundStyle(palette.ink)
                                    // Easy to tap without taking more room.
                                    .padding(.horizontal, 12).padding(.vertical, 14).contentShape(.rect).padding(.horizontal, -12).padding(.vertical, -14)
                            }
                            .buttonStyle(.plain).accessibilityLabel("About this series")
                        }
                    }
                    HStack(spacing: 10) {
                        Button { if let next = record.next { actions.read(series, next, "series-cover") } } label: {
                            Text(!readable.isEmpty && read == readable.count ? "Read again" : record.marks.values.contains(where: \.isStarted) ? "Resume" : "Start").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(SolidButtonStyle())
                        .disabled(record.next == nil)
                        if library.contains(series.key) {
                            GlassCircle(title: "Download next 5 chapters", symbol: "arrow.down.to.line", size: 48) {
                                downloads.download(series, library.upcoming(series.key, count: 5))
                            }
                            .contextMenu {
                                ForEach([1, 10, 25], id: \.self) { count in
                                    Button(count == 1 ? "Download next chapter" : "Download next \(count) chapters") { downloads.download(series, library.upcoming(series.key, count: count)) }
                                }
                            }
                            .disabled(record.next == nil)
                        } else {
                            GlassCircle(title: "Add to library", symbol: "plus", size: 48) { Task { await library.add(series) } }
                        }
                    }
                }
                // Its own height, so a title never shrinks to match the cover.
                .fixedSize(horizontal: false, vertical: true)
            }
            facts(time, read: read, count: readable.count, last: record.marks.values.filter { $0.isStarted && $0.byHand != true }.map(\.updatedAt).max(), sub: sub)
        }
        .padding(.horizontal, pose.side).padding(.top, top).padding(.bottom, folded ? 16 : 0)
    }

    private var backdrop: some View {
        CoverArt(url: series.coverURL).blur(radius: 26).scaleEffect(1.2).overlay(palette.background.opacity(scheme == .light ? 0.74 : 0.6))
            .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
    }

    /// Three facts, and never a guess: without times it says what's known instead.
    private func facts(_ time: ReadingSummary, read: Int, count: Int, last: Date?, sub: Color) -> some View {
        let left = count - read
        let day = last.map { $0.formatted(.dateTime.month(.abbreviated).day()) } ?? "Never"
        let list: [(String, String)] = time.total < 1
            ? [("Read", "\(read)"), ("Left", "\(left)"), ("Last read", day)]
            : [("Time read", time.total.spent), ("Per chapter", time.average?.perChapter ?? "–"),
               ("To finish", count > 0 && left == 0 ? "Caught up" : time.average.map { ($0 * Double(left)).estimate } ?? "–")]
        return HStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.offset) { index, fact in
                if index > 0 { palette.fill.frame(width: 1, height: 45) }
                VStack(spacing: 0) {
                    Text(fact.1).font(.system(size: pose.kind == .folded ? 20 : 23, weight: .bold)).tracking(-0.4).foregroundStyle(palette.ink).frame(height: 28)
                    Text(fact.0).font(.system(size: 13)).foregroundStyle(sub)
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 8).frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore).accessibilityLabel(fact.0).accessibilityValue(fact.1)
            }
        }
        .frame(height: 58)
        .background(palette.panel, in: .rect(cornerRadius: 24))
    }

    private var details: String {
        let source = library.sources.source(series.sourceID)?.name ?? (series.sourceID.hasPrefix(SuwayomiSource.prefix) ? "Home server, not connected" : series.sourceID)
        return series.status == .unknown ? source : "\(source), \(series.status.rawValue)"
    }

    /// Up next always comes first, then the rest in your order.
    private func ordered(_ record: SeriesRecord, _ readable: [Chapter]) -> [Chapter] {
        let next = record.next.flatMap { record.marks[$0.id]?.finished == true ? nil : $0 }
        let first = next.map { [$0] } ?? [], rest = readable.filter { $0.id != next?.id }
        switch order {
        case .newest: return first + rest
        case .oldest: return first + rest.reversed()
        case .newestRead:
            let read = rest.filter { record.marks[$0.id]?.isStarted == true }.sorted { record.marks[$0.id]!.updatedAt > record.marks[$1.id]!.updatedAt }
            return first + read + rest.filter { record.marks[$0.id]?.isStarted != true }.reversed()
        }
    }

    private var chapterHeader: some View {
        SectionTitle(title: "Chapters") {
            Menu(unreadOnly || savedOnly ? "Filtered" : order.rawValue) {
                Picker("Order", selection: $order) { ForEach(ChapterOrder.allCases, id: \.self) { Text($0.rawValue) } }
                Toggle("Unread only", systemImage: "circle", isOn: $unreadOnly)
                Toggle("Downloaded only", systemImage: "arrow.down.circle", isOn: $savedOnly)
            }
        }
        .padding(.horizontal, pose.side)
    }

    private func chapterList(_ record: SeriesRecord, _ readable: [Chapter], _ time: ReadingSummary) -> some View {
        let list = ordered(record, readable).filter { chapter in
            (!unreadOnly || record.marks[chapter.id]?.finished != true) && (!savedOnly || downloads.state(series, chapter) == .saved)
        }
        let nextID = record.next.flatMap { record.marks[$0.id]?.finished == true ? nil : $0.id }
        let folded = pose.kind == .folded
        return ScrollView {
            LazyVStack(spacing: 0) {
                VStack(spacing: 0) {
                    if folded {
                        summary(record, readable, time).background { backdrop }
                        chapterHeader.padding(.top, 14).padding(.bottom, 4)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { above = $0 }
                Group {
                    // The saved list stays usable, but you should know it may be out of date.
                    if let problem, !list.isEmpty {
                        Text("Couldn't check for new chapters. \(problem)").font(.footnote).foregroundStyle(palette.sub).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                    }
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, chapter in
                        row(chapter, record.marks[chapter.id], isNext: chapter.id == nextID, time)
                            .overlay(alignment: .top) { if index > 0 { RowLine() } }
                            .background(chapter.id == nextID ? palette.fill : .clear)
                            .background(palette.row)
                            .clipShape(.rect(topLeadingRadius: index == 0 ? 26 : 0, bottomLeadingRadius: index == list.count - 1 ? 26 : 0,
                                             bottomTrailingRadius: index == list.count - 1 ? 26 : 0, topTrailingRadius: index == 0 ? 26 : 0))
                    }
                    if list.isEmpty { emptyList }
                }
                .padding(.horizontal, pose.side)
            }
            .padding(.bottom, 24 + pose.insets.bottom)
        }
        .scrollIndicators(.hidden)
        .refreshable { await refresh() }
        .holdsPlace(above: above)
        .topBar(spacing: folded ? 0 : 4) {
            if !folded { chapterHeader.padding(.top, pose.kind == .landscape ? (inline == nil ? max(60, pose.insets.top) : top - 4) : 2).padding(.bottom, 4) }
        }
    }

    @ViewBuilder private var emptyList: some View {
        if unreadOnly || savedOnly {
            Text("No chapters match").foregroundStyle(palette.sub).padding(40)
        } else if let problem {
            ContentUnavailableView {
                Label("Couldn't load chapters", systemImage: "wifi.exclamationmark")
            } description: { Text(problem) } actions: { Button("Try again") { Task { await refresh() } }.buttonStyle(.glass) }
        } else if loading {
            ProgressView().padding(40)
        } else {
            Text("No chapters you can read here").foregroundStyle(palette.sub).padding(40)
        }
    }

    private func row(_ chapter: Chapter, _ mark: ReadMark?, isNext: Bool, _ time: ReadingSummary) -> some View {
        Button { actions.read(series, chapter, "series-cover") } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 6) {
                        Text(chapter.label).font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink).lineLimit(1)
                        if downloads.state(series, chapter) == .saved {
                            Image(systemName: "arrow.down.circle.fill").font(.footnote).foregroundStyle(palette.sub).accessibilityLabel("Downloaded")
                        }
                    }
                    if let when = when(chapter, mark, isNext) { Text(when).font(.system(size: 13)).foregroundStyle(palette.sub).lineLimit(1) }
                }
                Spacer(minLength: 0)
                Text(status(chapter, mark, isNext, time)).font(.system(size: 15, weight: isNext ? .semibold : .regular)).foregroundStyle(palette.ink).fixedSize()
            }
            .padding(.horizontal, 18).frame(minHeight: 58).contentShape(.rect)
        }
        .buttonStyle(.tapOnly)
        .contextMenu {
            if mark?.finished == true {
                Button("Mark as unread", systemImage: "circle") { Task { await library.setRead(false, [chapter], series: series) } }
            } else {
                Button("Mark as read", systemImage: "checkmark.circle") { Task { await library.setRead(true, [chapter], series: series) } }
            }
            Button("Mark earlier as read", systemImage: "text.badge.checkmark") { earlier = unreadBefore(chapter) }
            if let item = downloads.saved.first(where: { $0.id == "\(series.sourceID)/\(chapter.id)" }) {
                Button("Delete download", systemImage: "trash", role: .destructive) { downloads.delete(item) }
            } else {
                Button("Download", systemImage: "arrow.down.to.line") { downloads.download(series, [chapter]) }
            }
        }
    }

    private func unreadBefore(_ chapter: Chapter) -> [Chapter] {
        let record = record, list = record.readable
        guard let index = list.firstIndex(where: { $0.id == chapter.id }) else { return [] }
        return list[(index + 1)...].filter { record.marks[$0.id]?.finished != true }
    }

    /// The line under a chapter's name.
    private func when(_ chapter: Chapter, _ mark: ReadMark?, _ isNext: Bool) -> String? {
        if isNext { return "Up next" }
        if let mark, mark.finished { return "Read \(mark.updatedAt.formatted(.dateTime.month(.abbreviated).day()))" }
        return chapter.publishedAt?.formatted(.dateTime.month(.abbreviated).day().year())
    }

    private func status(_ chapter: Chapter, _ mark: ReadMark?, _ isNext: Bool, _ time: ReadingSummary) -> String {
        switch downloads.state(series, chapter) {
        case .waiting: return "Waiting"
        case .saving(let part): return "Saving \(part.formatted(.percent.precision(.fractionLength(0))))"
        case .failed: return "Download failed"
        default: break
        }
        if let mark, mark.isStarted, !mark.finished { return mark.pageCount > mark.page ? "Page \(mark.page + 1) of \(mark.pageCount)" : "Page \(mark.page + 1)" }
        if isNext { return time.average.map { "About \($0.spent)" } ?? "" }
        guard mark?.finished == true, let seconds = time.seconds(chapter), seconds >= ReadSession.shortest else { return "" }
        return seconds.spent
    }
}

extension Error {
    var plainMessage: String {
        switch self as? SourceError {
        case .offline: "You're offline."
        case .rateLimited: "Too many requests. Try again in a minute."
        case .blocked: "The source refused the request."
        case .notFound: "This is no longer available."
        case .serverUnavailable: "The site is having trouble."
        case .noPages: "This chapter has no pages to read here."
        case .badResponse: "The site sent something unexpected."
        case nil: (self as? URLError)?.code == .notConnectedToInternet ? "You're offline." : "Something went wrong."
        }
    }
}
