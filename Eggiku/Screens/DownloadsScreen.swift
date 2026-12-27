import EggikuSourceAPI
import SwiftUI

struct DownloadsScreen: View {
    @Environment(DownloadStore.self) private var downloads
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = settings
        NavigationStack {
            List {
                Section {
                    Toggle("Save next chapters on Wi-Fi", isOn: $settings.savesNext).tint(.green)
                    Toggle("Delete after reading", isOn: $settings.deletesRead).tint(.green)
                } footer: { Text("Keeps the next 3 chapters of what you're reading on this iPhone.") }
                if let problem = downloads.problem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
                ForEach(Dictionary(grouping: downloads.saved, by: \.series.key).sorted { $0.value[0].series.title < $1.value[0].series.title }, id: \.key) { _, items in
                    Section(items[0].series.title) {
                        ForEach(items) { item in
                            LabeledContent(item.chapter.label, value: item.bytes.formatted(.byteCount(style: .file)))
                        }
                        .onDelete { places in places.map { items[$0] }.forEach(downloads.delete) }
                    }
                }
            }
            .overlay { if downloads.saved.isEmpty { ContentUnavailableView("No downloads", systemImage: "arrow.down.circle") } }
            .navigationTitle("Downloads")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
    }
}

/// Shows where a chapter's download is, and starts it.
struct DownloadButton: View {
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.palette) private var palette
    var series: Series
    var chapter: Chapter

    var body: some View {
        let state = downloads.state(series, chapter)
        Button { downloads.download(series, [chapter]) } label: {
            Group {
                switch state {
                case .none: Image(systemName: "arrow.down.to.line")
                case .waiting: Image(systemName: "clock")
                case .saving(let part): Image(systemName: "circle.dotted").overlay { Circle().trim(from: 0, to: part).stroke(lineWidth: 2.5).rotationEffect(.degrees(-90)) }
                case .saved: Image(systemName: "checkmark.circle.fill")
                case .failed: Image(systemName: "arrow.clockwise")
                }
            }
            .contentTransition(.symbolEffect(.replace))
            .font(.system(size: 18, weight: .semibold)).foregroundStyle(palette.ink)
            .frame(width: 44, height: 44).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(state != .none && state != .failed)
        .accessibilityLabel(Text(label(state)))
    }

    private func label(_ state: DownloadStore.State) -> String {
        switch state {
        case .none: "Download \(chapter.label)"
        case .waiting: "Waiting to download"
        case .saving(let part): "Downloading, \(part.formatted(.percent.precision(.fractionLength(0))))"
        case .saved: "Downloaded"
        case .failed: "Download failed. Try again"
        }
    }
}
