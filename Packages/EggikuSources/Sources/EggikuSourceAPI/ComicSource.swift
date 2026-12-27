import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// Where comics come from. IDs are permanent: the library and history are keyed to them.
public protocol ComicSource: Sendable {
    var id: String { get }
    var name: String { get }

    /// Page numbers start at 1.
    func search(_ query: SearchQuery, page: Int) async throws -> ResultPage<Series>
    func latest(page: Int) async throws -> ResultPage<Series>
    func popular(page: Int) async throws -> ResultPage<Series>
    func series(id: String) async throws -> Series
    /// Many at once, in any order. Ones the source doesn't have are left out.
    func series(ids: [String]) async throws -> [Series]
    /// Every chapter, newest first.
    func chapters(seriesID: String) async throws -> [Chapter]
    /// Page addresses can expire, so they are never saved.
    func pages(chapterID: String) async throws -> PageSet
    func reportImage(_ report: ImageReport) async
}

extension ComicSource {
    public func series(ids: [String]) async throws -> [Series] {
        var all: [Series] = []
        for id in ids { do { all.append(try await series(id: id)) } catch SourceError.notFound {} }
        return all
    }
}

public enum SourceError: Error, Sendable, Equatable {
    case offline, notFound, blocked, serverUnavailable, badResponse, noPages
    case rateLimited(retryAt: Date?)
}
