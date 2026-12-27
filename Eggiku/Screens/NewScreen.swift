import EggikuSourceAPI
import SwiftUI

struct NewScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions

    private var days: [(day: Date, items: [NewChapter])] {
        Dictionary(grouping: library.news.filter { library.contains($0.series.key) }) { Calendar.current.startOfDay(for: $0.foundAt) }
            .sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(days.enumerated()), id: \.element.day) { index, group in
                    section(group.day, group.items, splits: index == 0 && pose.kind == .unfolded)
                        // With the phone open, the second day starts below the crease.
                        .frame(minHeight: index == 0 && pose.kind == .unfolded && days.count > 1 && group.items.count <= 4 ? max(0, pose.lowerStart + 4 - headerHeight) : nil, alignment: .top)
                }
                if days.isEmpty {
                    ContentUnavailableView("Nothing new yet", systemImage: "bell", description: Text("New chapters from your library show up here."))
                        .padding(.top, 80)
                }
            }
            .padding(.horizontal, pose.side).padding(.bottom, 90)
        }
        .scrollIndicators(.hidden)
        .refreshable { await library.refreshLibrary() }
        .task(id: library.news.count) { for series in Set(library.news.map(\.series)) { await library.record(for: series) } }
        .safeAreaInset(edge: .top, spacing: 0) {
            PageTitle(title: "New", symbol: "line.3.horizontal", buttonTitle: "Settings", zoomID: "settings", action: actions.settings)
                .padding(.horizontal, pose.side).padding(.bottom, 8).padding(.top, pose.insets.top > 20 ? 0 : 20 - pose.insets.top)
        }
    }

    /// Four rows end above the crease, even when the status area is tall.
    private var rowHeight: CGFloat {
        pose.kind == .folded ? 74 : pose.kind == .unfolded ? min(80, max(69, (pose.roomAboveCrease - 33) / 4)) : 80
    }

    private var headerHeight: CGFloat { max(20, pose.insets.top) + 52 }

    private func section(_ day: Date, _ items: [NewChapter], splits: Bool) -> some View {
        VStack(spacing: 0) {
            SectionTitle(title: "\(name(day))") { Text(items.count == 1 ? "1 chapter" : "\(items.count) chapters") }
            // With the phone open, four rows fit above the crease and the rest carry on below it.
            if splits, items.count > 4 {
                rows(items.prefix(4)).frame(minHeight: max(0, pose.lowerStart + 4 - headerHeight - 33), alignment: .top)
                rows(items.dropFirst(4))
            } else { rows(items[...]) }
        }
    }

    private func rows(_ items: ArraySlice<NewChapter>) -> some View {
        Group26 {
            ForEach(items) { item in
                if item.id != items.first?.id { RowLine() }
                row(item)
            }
        }
    }

    private func name(_ day: Date) -> String {
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        return day.formatted(.dateTime.weekday(.wide).month().day())
    }

    private func row(_ item: NewChapter) -> some View {
        let folded = pose.kind == .folded
        let zoomID = "new-\(item.id)"
        return HStack(spacing: 0) {
        Button { actions.read(item.series, item.chapter, zoomID) } label: {
            HStack(spacing: 14) {
                CoverArt(url: item.series.coverURL).frame(width: folded ? 40 : 45, height: folded ? 58 : 65)
                    .clipShape(.rect(cornerRadius: 9)).zoomSource(zoomID, cornerRadius: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.series.title).font(.callout.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(1)
                    Text(item.chapter.label).font(.footnote).foregroundStyle(palette.sub).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 12).frame(minHeight: rowHeight).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open series", systemImage: "books.vertical") { actions.open(item.series, zoomID) }
            Button("Mark as read", systemImage: "checkmark.circle") { Task { await library.setRead(true, [item.chapter], series: item.series) } }
        }
        .opacity(library.records[item.series.key]?.marks[item.chapter.id]?.finished == true ? 0.6 : 1)
            DownloadButton(series: item.series, chapter: item.chapter).padding(.trailing, 14)
        }
    }
}
