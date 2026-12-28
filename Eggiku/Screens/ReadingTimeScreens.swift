import EggikuSourceAPI
import SwiftUI

/// How long is left at your pace, and how long you've spent. Tap for the rest.
struct ReadingTimeCard: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.palette) private var palette
    var series: Series
    @State private var isOpen = false

    var body: some View {
        let entry = library.entry(series.key), time = SeriesTime(library.records[series.key]?.times)
        let left = entry.map { library.catchUp($0) } ?? 0
        if left > 0 || time.total >= 60 {
            VStack(spacing: 0) {
                Button { withAnimation(Motion.quick) { isOpen.toggle() } } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "clock").font(.system(size: 18, weight: .semibold)).foregroundStyle(palette.ink).accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(left > 0 ? "About \(left.readingTime) to catch up" : "\(time.total.readingTime) read")
                                .font(.callout.weight(.semibold)).foregroundStyle(palette.ink)
                            if let detail = detail(left, time) { Text(detail).font(.footnote).foregroundStyle(palette.sub) }
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(palette.sub)
                            .rotationEffect(.degrees(isOpen ? 180 : 0)).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 18).frame(minHeight: 60).contentShape(.rect)
                }
                .buttonStyle(.tapOnly)
                .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton)
                if isOpen {
                    line("Time read", time.total >= 1 ? time.total.readingTime : "None yet")
                    line("Chapters timed", time.chapters.formatted())
                    if let average = time.average { line("Average chapter", average.readingTime) }
                    if let longest = time.longest { line("Longest chapter", longest.readingTime) }
                    if let entry, entry.left > 0 { line("Pace used", "\((entry.pace ?? library.secondsPerChapter()).readingTime) a chapter") }
                }
            }
            .background(palette.row, in: .rect(cornerRadius: 26))
            .padding(.bottom, 12)
        }
    }

    private func detail(_ left: Double, _ time: SeriesTime) -> String? {
        var parts: [String] = []
        if left > 0, time.total >= 60 { parts.append("\(time.total.readingTime) read") }
        if let day = library.doneBy(left) { parts.append(Calendar.current.isDateInToday(day) ? "done today at your pace" : "done by \(day.formatted(.dateTime.month(.abbreviated).day()))") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    private func line(_ title: LocalizedStringKey, _ value: String) -> some View {
        VStack(spacing: 0) {
            RowLine()
            SettingRow(title: title, height: 46) { Text(value) }
        }
    }
}

/// Your reading time across the whole app.
struct ReadingTimeScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let timed = library.entries.filter { ($0.seconds ?? 0) >= 60 }.sorted { $0.seconds! > $1.seconds! }
        let usual = library.secondsPerChapter()
        let left = library.entries.reduce(0) { $0 + library.catchUp($1, usual: usual) }
        let streak = library.streak()
        NavigationStack {
            Form {
                Section("You") {
                    LabeledContent("Today", value: time(library.readingTime(days: 1)))
                    LabeledContent("Last 7 days", value: time(library.readingTime(days: 7)))
                    LabeledContent("Chapters, last 7 days", value: library.chaptersRead(days: 7), format: .number)
                    LabeledContent("Streak", value: streak == 1 ? "1 day" : "\(streak) days")
                }
                Section {
                    LabeledContent("Time read", value: time(timed.reduce(0) { $0 + $1.seconds! }))
                    LabeledContent("Your pace", value: "\(usual.readingTime) a chapter")
                    if left > 0 { LabeledContent("To catch up on everything", value: "About \(left.readingTime)") }
                } header: { Text("Your library") } footer: {
                    Text("The clock stops when the page hasn't moved for 30 seconds. Until you've read 5 chapters here, your pace is taken as 5 minutes a chapter.")
                }
                if !timed.isEmpty {
                    Section("Most read") {
                        ForEach(timed.prefix(10)) { LabeledContent($0.series.title, value: $0.seconds!.readingTime) }
                    }
                }
            }
            .navigationTitle("Reading time").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
    }

    private func time(_ seconds: Double) -> String { seconds < 1 ? "None yet" : seconds.readingTime }
}
