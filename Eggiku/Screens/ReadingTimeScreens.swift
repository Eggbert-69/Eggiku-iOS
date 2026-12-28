import EggikuSourceAPI
import SwiftUI

/// Your reading time across everything you've read.
struct ReadingTimeScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    private struct Total: Identifiable { var id: SeriesKey; var title: String; var seconds: Double }
    @State private var totals: [Total] = []
    @State private var days: [Date: Double] = [:]
    @State private var isReady = false

    var body: some View {
        NavigationStack {
            Form {
                if !isReady { ProgressView().frame(maxWidth: .infinity) } else if totals.isEmpty {
                    Text("Nothing timed yet").foregroundStyle(.secondary)
                } else {
                    Section {
                        LabeledContent("Today", value: time(last(1)))
                        LabeledContent("Last 7 days", value: time(last(7)))
                        LabeledContent("All time", value: time(totals.reduce(0) { $0 + $1.seconds }))
                    }
                    Section("Most read") {
                        ForEach(totals.prefix(10)) { LabeledContent($0.title, value: $0.seconds.spent) }
                    }
                }
            }
            .navigationTitle("Reading time").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .task { await add() }
    }

    private func add() async {
        let titles = Dictionary(library.history.map { ($0.id, $0.series.title) } + library.entries.map { ($0.id, $0.series.title) }) { first, _ in first }
        for (key, title) in titles where library.readingIndex.series.contains(key) {
            let log = await library.log(for: key)
            let seconds = log.reduce(0) { $0 + $1.seconds }
            if seconds >= 1 { totals.append(Total(id: key, title: title, seconds: seconds)) }
            for session in log { days[Calendar.current.startOfDay(for: session.start), default: 0] += session.seconds }
        }
        totals.sort { $0.seconds > $1.seconds }
        isReady = true
    }

    private func last(_ count: Int) -> Double {
        let today = Calendar.current.startOfDay(for: .now)
        return (0..<count).reduce(0) { sum, back in sum + (Calendar.current.date(byAdding: .day, value: -back, to: today).flatMap { days[$0] } ?? 0) }
    }
    private func time(_ seconds: Double) -> String { seconds < 1 ? "None yet" : seconds.spent }
}
