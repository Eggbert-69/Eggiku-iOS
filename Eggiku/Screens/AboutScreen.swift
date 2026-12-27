import EggikuSourceAPI
import SwiftUI

/// The story, and who made it.
struct AboutScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    var series: Series
    @State private var latest: Series?
    @State private var isLoading = false

    var body: some View {
        let shown = latest ?? series
        NavigationStack {
            Form {
                Section("Story") {
                    if let story = Self.plain(shown.summary) { Text(story).textSelection(.enabled) } else if isLoading { ProgressView() } else {
                        Text("No description").foregroundStyle(.secondary)
                    }
                }
                Section {
                    if !shown.authors.isEmpty { LabeledContent("Story by", value: shown.authors.formatted()) }
                    if !shown.artists.isEmpty, shown.artists != shown.authors { LabeledContent("Art by", value: shown.artists.formatted()) }
                    if shown.status != .unknown { LabeledContent("Status", value: shown.status.rawValue.capitalized) }
                    if !shown.tags.isEmpty { LabeledContent("Tags", value: shown.tags.formatted(.list(type: .and, width: .narrow))) }
                }
                if !shown.alternateTitles.isEmpty {
                    Section("Also called") { ForEach(shown.alternateTitles.prefix(8), id: \.self) { Text($0) } }
                }
            }
            .navigationTitle(shown.title).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .task {
            // Series saved by an older version may not have their story.
            guard series.summary == nil, let source = library.sources.source(series.sourceID) else { return }
            isLoading = true
            latest = try? await source.series(id: series.id)
            isLoading = false
        }
    }

    /// Descriptions often carry Markdown. Only the words are kept, so nothing in them can be tapped.
    static func plain(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let styled = try? AttributedString(markdown: text, options: options) else { return text }
        return String(styled.characters)
    }
}
