import EggikuSourceAPI
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Your whole library in one file: series, categories, chapters and what you've read.
/// Downloads, comics in My files, and sign-ins aren't in it.
nonisolated struct LibraryBackup: Codable, Sendable {
    struct Item: Codable, Sendable {
        var entry: LibraryEntry
        var record: SeriesRecord
    }
    struct Log: Codable, Sendable {
        var series: SeriesKey
        var sessions: [ReadSession]
    }
    enum Failure: Error { case damagedLibrary, notABackup, tooNew, tooLarge }

    static let kind = "eggiku-iphone-library"
    static let version = 1

    var kind = Self.kind
    var version = Self.version
    var madeAt = Date.now
    var items: [Item]
    var news: [NewChapter]
    var history: [HistoryItem]?
    /// In your order. Older backups don't have this.
    var categories: [String]?
    /// Every sitting, including for series that aren't in the library.
    var logs: [Log]?
    var ratings: [String: Int]?

    func data() throws -> Data { try JSONEncoder().encode(self) }

    init(items: [Item], news: [NewChapter], history: [HistoryItem], categories: [String]? = nil, logs: [Log]? = nil, ratings: [String: Int]? = nil) {
        self.items = items
        self.news = news
        self.history = history
        self.categories = categories
        self.logs = logs
        self.ratings = ratings
    }

    init(data: Data) throws {
        struct Header: Decodable { var kind: String, version: Int }
        guard let header = try? JSONDecoder().decode(Header.self, from: data), header.kind == Self.kind else { throw Failure.notABackup }
        guard header.version <= Self.version else { throw Failure.tooNew }
        do { self = try JSONDecoder().decode(Self.self, from: data) } catch { throw Failure.notABackup }
    }

    @concurrent static func read(_ url: URL) async throws -> LibraryBackup {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        var problem: NSError?
        var result: Result<LibraryBackup, any Error> = .failure(CocoaError(.fileReadUnknown))
        // Waits for files that Drive or iCloud still have to fetch.
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { place in
            result = Result {
                let size = try place.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                guard size <= 200 << 20 else { throw Failure.tooLarge }
                return try LibraryBackup(data: Data(contentsOf: place))
            }
        }
        if let problem { throw problem }
        return try result.get()
    }
}

/// Hands a finished backup to the Files app.
nonisolated struct BackupDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    var data: Data

    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}
