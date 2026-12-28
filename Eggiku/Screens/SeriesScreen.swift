import EggikuSourceAPI
import EggikuSuwayomi
import SwiftUI

enum ChapterOrder: String, CaseIterable {
    case newestRead = "Newest read first", newest = "Newest first", oldest = "Oldest first"
}

struct SeriesScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @Environment(\.colorScheme) private var scheme
    var series: Series
    @AppStorage("chapters.order") private var order = ChapterOrder.newestRead
    @State private var namesCategory = false
    @State private var categoryName = ""
    @State private var unreadOnly = false
    @State private var savedOnly = false
    @State private var earlier: [Chapter] = []
    @State private var loading = false
    @State private var problem: String?
    @State private var showsAbout = false

    private var record: SeriesRecord { library.records[series.key] ?? SeriesRecord() }

    var body: some View {
        let layout = pose.kind == .landscape ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
        let record = record
        let readable = record.readable
        layout {
            summary(record, readable)
                .frame(width: pose.kind == .landscape ? pose.crease.midX : nil,
                       height: pose.kind == .landscape ? nil : pose.kind == .folded ? min(316, pose.size.height * 0.47) + max(0, pose.insets.top - 20) : pose.crease.midY)
            chapterList(record, readable)
        }
        .ignoresSafeArea()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    SeriesMenu(series: series, library: library, downloads: downloads)
                    if library.contains(series.key) { Button("New category", systemImage: "folder.badge.plus") { namesCategory = true } }
                    if let url = series.webURL { Link(destination: url) { Label("Open website", systemImage: "safari") } }
                }
            }
        }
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
            await library.record(for: series)
            await refresh()
        }
    }

    private func refresh() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do { try await library.refresh(series); problem = nil } catch is CancellationError {} catch { problem = error.plainMessage }
    }

    private func summary(_ record: SeriesRecord, _ readable: [Chapter]) -> some View {
        let folded = pose.kind == .folded
        let read = readable.count { record.marks[$0.id]?.finished == true }
        let light = scheme == .light
        let sub = light ? palette.ink.opacity(0.85) : palette.sub
        // With the phone open, the cover fits between the buttons and the crease.
        let top = max(82, pose.insets.top + 10)
        let tall = max(160, min(304, pose.crease.minY - top - 20))
        let cover: CGSize = switch pose.kind {
        case .folded: CGSize(width: 128, height: 184)
        case .landscape: CGSize(width: 150, height: 215)
        case .unfolded: CGSize(width: tall * 212 / 304, height: tall)
        }
        return ZStack(alignment: .bottom) {
            CoverArt(url: series.coverURL).blur(radius: 26).scaleEffect(1.2).overlay(palette.background.opacity(light ? 0.7 : 0.55)).clipped()
            HStack(spacing: folded ? 18 : 26) {
                CoverArt(url: series.coverURL)
                    .frame(width: cover.width, height: cover.height)
                    .clipShape(.rect(cornerRadius: 18))
                    .zoomSource("series-cover", cornerRadius: 18)
                    .shadow(color: .black.opacity(0.4), radius: 14, y: 10)
                VStack(alignment: .leading, spacing: folded ? 10 : 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(series.title).font(.system(size: folded ? 28 : pose.kind == .landscape ? 30 : 40, weight: .bold))
                            .lineLimit(3).minimumScaleFactor(0.6).foregroundStyle(palette.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text(details).font(.subheadline).foregroundStyle(sub).lineLimit(2)
                    }
                    ProgressLine(value: readable.isEmpty ? 0 : Double(read) / Double(readable.count))
                    HStack {
                        Text("\(read) of \(readable.count) read").font(.footnote).foregroundStyle(sub)
                        Spacer(minLength: 8)
                        Button { showsAbout = true } label: {
                            Text("About").font(.footnote.weight(.semibold)).foregroundStyle(palette.ink)
                                // Easy to tap without taking more room.
                                .padding(.horizontal, 12).padding(.vertical, 14).contentShape(.rect).padding(.horizontal, -12).padding(.vertical, -14)
                        }
                        .buttonStyle(.plain).accessibilityLabel("About this series")
                    }
                    HStack(spacing: 10) {
                        Button { if let next = record.next { actions.read(series, next, "series-cover") } } label: {
                            Text(record.marks.values.contains(where: \.isStarted) ? "Resume" : "Start").frame(maxWidth: .infinity)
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
            }
            .padding(.horizontal, pose.side).padding(.bottom, folded ? 18 : pose.kind == .landscape ? 60 : max(20, pose.crease.midY - top - tall))
        }
    }

    private var details: String {
        let source = library.sources.source(series.sourceID)?.name ?? (series.sourceID.hasPrefix(SuwayomiSource.prefix) ? "Home server, not connected" : series.sourceID)
        let first = series.status == .unknown ? source : "\(source), \(series.status.rawValue)"
        return series.authors.isEmpty ? first : first + "\n" + series.authors.prefix(2).joined(separator: ", ")
    }

    private func ordered(_ record: SeriesRecord, _ readable: [Chapter]) -> [Chapter] {
        switch order {
        case .newest: return readable
        case .oldest: return readable.reversed()
        case .newestRead:
            let next = record.next
            let rest = readable.filter { $0.id != next?.id }
            let read = rest.filter { record.marks[$0.id]?.isStarted == true }
            let unread = rest.filter { record.marks[$0.id]?.isStarted != true }
            return (next.map { [$0] } ?? []) + read + unread.reversed()
        }
    }

    private func chapterList(_ record: SeriesRecord, _ readable: [Chapter]) -> some View {
        let list = ordered(record, readable).filter { chapter in
            (!unreadOnly || record.marks[chapter.id]?.finished != true) && (!savedOnly || downloads.state(series, chapter) == .saved)
        }
        let nextID = record.next?.id
        return ScrollView {
            LazyVStack(spacing: 0) {
                ReadingTimeCard(series: series)
                // The saved list stays usable, but you should know it may be out of date.
                if let problem, !list.isEmpty {
                    Text("Couldn't check for new chapters. \(problem)").font(.footnote).foregroundStyle(palette.sub).frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 8)
                }
                ForEach(Array(list.enumerated()), id: \.element.id) { index, chapter in
                    row(chapter, record.marks[chapter.id], record.times?[chapter.id], isNext: chapter.id == nextID)
                        .overlay(alignment: .top) { if index > 0 { RowLine() } }
                        .background(palette.row)
                        .clipShape(.rect(topLeadingRadius: index == 0 ? 26 : 0, bottomLeadingRadius: index == list.count - 1 ? 26 : 0,
                                         bottomTrailingRadius: index == list.count - 1 ? 26 : 0, topTrailingRadius: index == 0 ? 26 : 0))
                }
                if list.isEmpty { emptyList }
            }
            .padding(.horizontal, pose.side).padding(.bottom, 24 + pose.insets.bottom)
        }
        .scrollIndicators(.hidden)
        .refreshable { await refresh() }
        .topBar(spacing: 4) {
            SectionTitle(title: "Chapters") {
                Menu(unreadOnly || savedOnly ? "Filtered" : order.rawValue) {
                    Picker("Order", selection: $order) { ForEach(ChapterOrder.allCases, id: \.self) { Text($0.rawValue) } }
                    Toggle("Unread only", systemImage: "circle", isOn: $unreadOnly)
                    Toggle("Downloaded only", systemImage: "arrow.down.circle", isOn: $savedOnly)
                }
            }
            .padding(.horizontal, pose.side)
            .padding(.top, pose.kind == .landscape ? max(60, pose.insets.top) : 16).padding(.bottom, 4)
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

    private func row(_ chapter: Chapter, _ mark: ReadMark?, _ time: Double?, isNext: Bool) -> some View {
        Button { actions.read(series, chapter, "series-cover") } label: {
            HStack {
                Text(chapter.label).font(.callout.weight(.semibold)).foregroundStyle(palette.ink)
                    .opacity(mark?.finished == true ? 0.72 : 1).lineLimit(1)
                if downloads.state(series, chapter) == .saved {
                    Image(systemName: "arrow.down.circle.fill").font(.footnote).foregroundStyle(palette.sub).accessibilityLabel("Downloaded")
                }
                Spacer(minLength: 12)
                Text(status(chapter, mark, time, isNext)).font(.footnote).foregroundStyle(palette.sub)
            }
            .padding(.horizontal, 18).frame(minHeight: pose.kind == .folded ? 53 : 56).contentShape(.rect)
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

    private func status(_ chapter: Chapter, _ mark: ReadMark?, _ time: Double?, _ isNext: Bool) -> String {
        switch downloads.state(series, chapter) {
        case .waiting: return "Waiting"
        case .saving(let part): return "Saving \(part.formatted(.percent.precision(.fractionLength(0))))"
        case .failed: return "Download failed"
        default: break
        }
        if let mark, mark.isStarted, !mark.finished { return mark.pageCount > mark.page ? "Page \(mark.page + 1) of \(mark.pageCount)" : "Page \(mark.page + 1)" }
        if isNext { return "Up next" }
        if let mark, mark.finished {
            let day = "Read \(mark.updatedAt.formatted(.dateTime.month(.abbreviated).day()))"
            return if let time, time >= 60 { "\(day), \(time.readingTime)" } else { day }
        }
        return chapter.publishedAt?.formatted(.dateTime.month(.abbreviated).day().year()) ?? ""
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
