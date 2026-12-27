import EggikuSourceAPI
import Foundation

/// Sends source requests. Keeps no cookies and no sign-ins.
nonisolated struct WebTransport: HTTPTransport {
    private let session: URLSession = {
        let setup = URLSessionConfiguration.ephemeral
        setup.httpCookieStorage = nil
        setup.urlCredentialStorage = nil
        setup.timeoutIntervalForRequest = 30
        return URLSession(configuration: setup)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await Self.send(request, session) }

    static func send(_ request: URLRequest, _ session: URLSession) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw SourceError.badResponse }
            return (data, response)
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw error.isOffline ? SourceError.offline : SourceError.serverUnavailable
        }
    }
}

extension URLError {
    nonisolated var isOffline: Bool {
        [.notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff].contains(code)
    }
}
