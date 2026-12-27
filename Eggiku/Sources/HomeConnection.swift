import EggikuSourceAPI
import EggikuSuwayomi
import Foundation
import Synchronization

/// Stays on the address you entered. A redirect could otherwise carry your sign-in somewhere else.
private nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? { nil }
}

/// One signed-in account on your home server. The address and password live here and go nowhere else.
nonisolated final class HomeConnection: HTTPTransport {
    let profile: String
    private let address: URL
    private let authorization: String?
    private let session: URLSession
    private let wifiSession: URLSession

    init(profile: String, address: URL, username: String, password: String, configuration: URLSessionConfiguration = .ephemeral) {
        self.profile = profile
        self.address = address
        authorization = username.isEmpty ? nil : "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        // Nothing from your server is written to the image cache on disk.
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
        configuration.allowsCellularAccess = false
        configuration.allowsExpensiveNetworkAccess = false
        configuration.allowsConstrainedNetworkAccess = false
        wifiSession = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func close() {
        session.invalidateAndCancel()
        wifiSession.invalidateAndCancel()
    }

    /// Only the path of the request is used, and only for requests made for this account.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let url = request.url, url.scheme == SuwayomiServer.scheme, url.host() == profile, url.path() == "/api/graphql" else { throw SourceError.badResponse }
        return try await load(url.path(), like: request, session)
    }

    func picture(_ url: URL, wifiOnly: Bool) async throws -> (Data, HTTPURLResponse) {
        guard url.host() == profile, let path = SuwayomiServer.path(of: url) else { throw SourceError.notFound }
        return try await load(path, like: nil, wifiOnly ? wifiSession : session)
    }

    private func load(_ path: String, like original: URLRequest?, _ session: URLSession) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: path, relativeTo: address)?.absoluteURL else { throw SourceError.badResponse }
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.httpMethod = original?.httpMethod
        request.httpBody = original?.httpBody
        if original != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return try await WebTransport.send(request, session)
    }
}

/// Lets picture loading find the signed-in account. Pictures from any other account are refused.
nonisolated final class HomeAccess: Sendable {
    static let shared = HomeAccess()
    private let current = Mutex<HomeConnection?>(nil)

    func connection(_ profile: String?) -> HomeConnection? {
        current.withLock { $0?.profile == profile ? $0 : nil }
    }
    func use(_ connection: HomeConnection?) {
        let old = current.withLock { place in
            let old = place
            place = connection
            return old
        }
        if old !== connection { old?.close() }
    }
}

/// For sync: keeps no cookies and never follows a redirect with your key.
nonisolated struct StrictTransport: HTTPTransport {
    private let session: URLSession = {
        let setup = URLSessionConfiguration.ephemeral
        setup.urlCache = nil
        setup.httpCookieStorage = nil
        setup.urlCredentialStorage = nil
        return URLSession(configuration: setup, delegate: NoRedirects(), delegateQueue: nil)
    }()
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) { try await WebTransport.send(request, session) }
}
