import Foundation

/// Saves small files in order, and never writes over one it couldn't read.
public actor SafeFiles {
    public enum Failure: Error { case unreadable }

    private let folder: URL
    private var unreadable: Set<String> = []
    private var written: [String: Int] = [:]

    public init(folder: URL) { self.folder = folder }

    /// Returns nil only when the file doesn't exist yet.
    public func load<Value: Decodable & Sendable>(_ type: Value.Type, _ name: String) throws -> Value? {
        let url = folder.appending(path: name)
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else { return nil }
        do {
            let value = try JSONDecoder().decode(type, from: Data(contentsOf: url))
            unreadable.remove(name)
            return value
        } catch {
            unreadable.insert(name)
            throw Failure.unreadable
        }
    }

    /// Saves can arrive out of order, so one older than what's on disk is skipped.
    public func save<Value: Encodable & Sendable>(_ value: Value, _ name: String, revision: Int) throws {
        guard !unreadable.contains(name) else { throw Failure.unreadable }
        guard revision > written[name] ?? 0 else { return }
        let url = folder.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        written[name] = revision
    }
}
