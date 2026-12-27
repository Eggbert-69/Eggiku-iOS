import EggikuSourceAPI
import SwiftUI

/// The choices for a series, used wherever its cover can be pressed.
struct SeriesMenu: View {
    var series: Series
    var library: LibraryStore
    var downloads: DownloadStore
    /// Opens the next chapter. Left out where there's already a button for it.
    var resume: ((Chapter) -> Void)?

    var body: some View {
        if let entry = library.entry(series.key) {
            if let resume, entry.nextLabel != nil {
                Button("Resume", systemImage: "book") { Task { if let next = await library.record(for: series).next { resume(next) } } }
            }
            Button("Download next 5 chapters", systemImage: "arrow.down.to.line") {
                Task {
                    await library.record(for: series)
                    downloads.download(series, library.upcoming(series.key, count: 5))
                }
            }
            .disabled(entry.left == 0)
            Menu("Categories", systemImage: "folder") {
                ForEach(library.categories, id: \.self) { name in
                    Toggle(name, isOn: Binding(get: { entry.categories.contains(name) }, set: { on in Task { await library.setCategory(name, on, key: series.key) } }))
                }
            }
            if let url = series.webURL { ShareLink(item: url) }
            Button("Remove from library", systemImage: "trash", role: .destructive) { Task { await library.remove(series.key) } }
        } else {
            Button("Add to library", systemImage: "plus") {
                Task {
                    await library.add(series)
                    // Fetches chapters too, so Resume works straight away.
                    try? await library.refresh(series)
                }
            }
            if let url = series.webURL { ShareLink(item: url) }
        }
    }
}
