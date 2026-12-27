import EggikuBackup
import EggikuSourceAPI
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum SyncProblem: Error, Sendable, Equatable {
    /// The key was refused.
    case signIn
    /// The server can't sync a few titles without touching the rest, so nothing was sent.
    case unsupported
    case badReply
}

/// One change to send: a chapter the shared library already has.
public struct SyncChange: Sendable, Hashable {
    public var chapterURL: String
    public var mark: SyncMark
    public var version: Int64
    public init(chapterURL: String, mark: SyncMark, version: Int64) {
        self.chapterURL = chapterURL
        self.mark = mark
        self.version = version
    }
}

/// Talks to SyncYomi in small slices, so the whole library is never downloaded, replaced or cleared.
/// SyncYomi splits a library into numbered parts. Only the parts holding chosen titles are asked for, and
/// anything else in them is dropped unread. A title left out is never treated as deleted.
public struct SyncYomiClient: Sendable {
    static let parts: UInt32 = 1024
    private static let needed: Set = ["parts", "known-fields", "keeps-unstated-lists"]
    /// Tells the server which details this app writes. It keeps everything else exactly as it was.
    private static let known = "manga=1,2,106,109;chapter=1,4,6,11,12;history=1,2"

    private let address: URL
    private let key: String
    private let deviceID: String
    private let transport: any HTTPTransport

    public init(address: URL, key: String, deviceID: String, transport: any HTTPTransport) {
        self.address = address
        self.key = key
        self.deviceID = deviceID
        self.transport = transport
    }

    static func part(of key: String) -> UInt32 {
        var crc: UInt32 = 0xffff_ffff
        for byte in key.utf8 {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? crc >> 1 ^ 0xedb8_8320 : crc >> 1 }
        }
        return ~crc % parts
    }

    /// Stops here unless the server promises to leave everything else alone.
    public func check() async throws {
        struct Reply: Decodable {
            struct Kinds: Decodable { var kinds: [String] }
            var version: Int
            var features: [String]?
            var knownFields: Kinds?
        }
        let (data, response) = try await send("capabilities", method: "GET", headers: [:], body: nil)
        if response.statusCode == 404 { throw SyncProblem.unsupported }
        try Self.accept(response)
        guard let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw SyncProblem.badReply }
        guard reply.version == 2, Self.needed.isSubset(of: reply.features ?? []),
              Set(["manga", "chapter", "history"]).isSubset(of: reply.knownFields?.kinds ?? []) else { throw SyncProblem.unsupported }
    }

    /// The shared copies of these titles. Sends nothing.
    public func fetch(_ keys: Set<String>) async throws -> AndroidBackup { try await exchange(keys, [:]) }

    /// Sends changes to titles just fetched, and returns the server's answer for them.
    public func push(_ changes: [String: (title: AndroidTitle, changes: [SyncChange])]) async throws -> AndroidBackup {
        try await exchange(Set(changes.keys), changes.mapValues { Self.record($0.title, $0.changes) })
    }

    private func exchange(_ keys: Set<String>, _ records: [String: [UInt8]]) async throws -> AndroidBackup {
        var result = AndroidBackup()
        for (part, keys) in Dictionary(grouping: keys, by: Self.part).sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            var body = WireWriter()
            for key in keys.sorted() { if let record = records[key] { body.data(1, record) } }
            let place = "\(part)/\(Self.parts)"
            let (data, response) = try await send("merge", method: "POST", headers: [
                "X-Sync-Full": "true", "X-Sync-Part": place, "X-Sync-Cursor": "0", "X-Sync-Known-Fields": Self.known,
                "Content-Type": "application/octet-stream"
            ], body: Data(body.bytes))
            try Self.accept(response)
            // Without this echo the reply could be the whole library, so it isn't read.
            guard response.value(forHTTPHeaderField: "X-Sync-Part") == place else { throw SyncProblem.unsupported }
            guard let reply = try? AndroidBackup(data: data, only: Set(keys)) else { throw SyncProblem.badReply }
            result.titles += reply.titles
            result.deletedTitles.formUnion(reply.deletedTitles.intersection(keys))
        }
        return result
    }

    /// The title itself goes back unchanged, so only the listed chapters can win.
    static func record(_ title: AndroidTitle, _ changes: [SyncChange]) -> [UInt8] {
        var record = WireWriter()
        record.number(1, title.source)
        record.text(2, title.url)
        for change in changes {
            let seconds = Int64(change.mark.at.timeIntervalSince1970)
            var chapter = WireWriter()
            chapter.text(1, change.chapterURL)
            if change.mark.place.finished { chapter.number(4, 1) }
            if change.mark.place.page > 0 { chapter.number(6, Int64(change.mark.place.page)) }
            chapter.number(11, seconds)
            chapter.number(12, change.version)
            record.data(16, chapter.bytes)
            var history = WireWriter()
            history.text(1, change.chapterURL)
            history.number(2, seconds * 1000)
            record.data(104, history.bytes)
        }
        record.number(106, title.lastModified)
        record.number(109, title.version)
        return record.bytes
    }

    private func send(_ path: String, method: String, headers: [String: String], body: Data?) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: address.appendingPathComponent("api/sync/v2/\(path)"), timeoutInterval: 60)
        request.httpMethod = method
        request.httpBody = body
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(key, forHTTPHeaderField: "X-API-Token")
        request.setValue(deviceID, forHTTPHeaderField: "X-Device-ID")
        request.setValue("iPhone", forHTTPHeaderField: "X-Device-Name")
        request.setValue("Eggiku", forHTTPHeaderField: "X-App-Name")
        return try await transport.send(request)
    }

    private static func accept(_ response: HTTPURLResponse) throws {
        switch response.statusCode {
        case 200:
            // A sign-in page from something in front of the server.
            if response.mimeType == "text/html" { throw SyncProblem.signIn }
        case 401, 403: throw SyncProblem.signIn
        case 400, 404, 405: throw SyncProblem.unsupported
        case 429: throw SourceError.rateLimited(retryAt: nil)
        case 500...: throw SourceError.serverUnavailable
        default: throw SyncProblem.badReply
        }
    }
}
