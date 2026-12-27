import EggikuSourceAPI
import SwiftUI

/// Everything you've read, newest first, whether or not it's in your library.
struct HistoryScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.actions) private var actions
    @State private var clears = false

    private var days: [(day: Date, items: [HistoryItem])] {
        Dictionary(grouping: library.history) { Calendar.current.startOfDay(for: $0.readAt) }
            .sorted { $0.key > $1.key }.map { ($0.key, $0.value.sorted { $0.readAt > $1.readAt }) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(days.enumerated()), id: \.element.day) { index, group in
                    section(group.day, group.items, isFirst: index == 0)
                        // With the phone open, the second day starts below the crease.
                        .frame(minHeight: index == 0 && pose.kind == .unfolded && days.count > 1 && group.items.count <= 4 ? max(0, pose.lowerStart + 4 - headerHeight) : nil, alignment: .top)
                }
                if library.loaded, library.history.isEmpty {
                    ContentUnavailableView("Nothing read yet", systemImage: "clock.arrow.circlepath", description: Text("What you read shows up here, so you can pick it up again."))
                        .padding(.top, 80)
                }
            }
            .padding(.horizontal, pose.side).padding(.bottom, 90)
        }
        .scrollIndicators(.hidden)
        .safeAreaInset(edge: .top, spacing: 0) {
            PageTitle(title: "History", symbol: "line.3.horizontal", buttonTitle: "Settings", zoomID: "settings", action: actions.settings)
                .padding(.horizontal, pose.side).padding(.bottom, 8).padding(.top, pose.insets.top > 20 ? 0 : 20 - pose.insets.top)
        }
        .alert("Clear your history?", isPresented: $clears) {
            Button("Cancel", role: .cancel) {}
            Button("Clear", role: .destructive) { Task { await library.clearHistory() } }
        } message: { Text("Your library and reading progress stay as they are.") }
    }

    /// Four rows end above the crease, even when the status area is tall.
    private var rowHeight: CGFloat {
        pose.kind == .folded ? 74 : pose.kind == .unfolded ? min(80, max(69, (pose.roomAboveCrease - 33) / 4)) : 80
    }
    private var headerHeight: CGFloat { max(20, pose.insets.top) + 52 }

    private func section(_ day: Date, _ items: [HistoryItem], isFirst: Bool) -> some View {
        VStack(spacing: 0) {
            SectionTitle(title: "\(name(day))") {
                if isFirst {
                    Button("Clear") { clears = true }.buttonStyle(.plain).padding(12).contentShape(.rect).padding(-12).accessibilityLabel("Clear history")
                }
            }
            if isFirst, pose.kind == .unfolded, items.count > 4 {
                rows(items.prefix(4)).frame(minHeight: max(0, pose.lowerStart + 4 - headerHeight - 33), alignment: .top)
                rows(items.dropFirst(4))
            } else { rows(items[...]) }
        }
    }

    private func rows(_ items: ArraySlice<HistoryItem>) -> some View {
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

    private func row(_ item: HistoryItem) -> some View {
        let folded = pose.kind == .folded
        let zoomID = "history-\(item.series.key.fileName)"
        let next = library.continuing(item)
        return HStack(spacing: 0) {
            Button { actions.open(item.series, zoomID) } label: {
                HStack(spacing: 14) {
                    CoverArt(url: item.series.coverURL).frame(width: folded ? 40 : 45, height: folded ? 58 : 65)
                        .clipShape(.rect(cornerRadius: 9)).zoomSource(zoomID, cornerRadius: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.series.title).font(.callout.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(1)
                        Text(details(item)).font(.footnote).foregroundStyle(palette.sub).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                }
                .padding(.leading, 12).frame(minHeight: rowHeight).contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let next {
                Button { actions.read(item.series, next, zoomID) } label: {
                    Text(item.finished ? "Next" : "Resume").font(.footnote.weight(.semibold)).foregroundStyle(palette.buttonInk)
                        .padding(.horizontal, 14).frame(minHeight: 34).background(palette.button, in: .capsule)
                        .padding(.vertical, 6).contentShape(.rect)
                }
                .buttonStyle(.plain).padding(.trailing, 14)
                .accessibilityLabel("\(item.finished ? "Next chapter of" : "Resume") \(item.series.title)")
            }
        }
        .contextMenu {
            Button("Open series", systemImage: "books.vertical") { actions.open(item.series, zoomID) }
            if !library.contains(item.series.key) { Button("Add to library", systemImage: "plus") { Task { await library.add(item.series) } } }
            Button("Remove from history", systemImage: "trash", role: .destructive) { Task { await library.forget(item.series.key) } }
        }
        // Finished chapters need the chapter list, to know what comes next.
        .task(id: item.finished) { if item.finished { await library.record(for: item.series) } }
    }

    private func details(_ item: HistoryItem) -> String {
        let place = item.finished ? "\(item.chapter.label) finished"
            : item.pageCount > item.page ? "\(item.chapter.label), page \(item.page + 1) of \(item.pageCount)" : item.chapter.label
        return library.contains(item.series.key) ? place : "\(place), not in library"
    }
}
