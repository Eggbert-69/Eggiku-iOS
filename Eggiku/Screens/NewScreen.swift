import EggikuSourceAPI
import SwiftUI

struct NewScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions

    private var days: [(day: Date, items: [NewChapter])] {
        Dictionary(grouping: library.news) { Calendar.current.startOfDay(for: $0.foundAt) }
            .sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(days.enumerated()), id: \.element.day) { index, group in
                    section(group.day, group.items)
                        // With the phone open, the second day starts below the crease.
                        .frame(minHeight: index == 0 && pose.kind == .unfolded && days.count > 1 ? max(0, pose.lowerStart + 4 - headerHeight) : nil, alignment: .top)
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

    private func section(_ day: Date, _ items: [NewChapter]) -> some View {
        VStack(spacing: 0) {
            SectionTitle(title: LocalizedStringKey(name(day))) { Text("\(items.count) chapters") }
            Group26 {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    if index > 0 { RowLine() }
                    row(item)
                }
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
            DownloadButton(series: item.series, chapter: item.chapter).padding(.trailing, 14)
        }
    }
}
