import EggikuSourceAPI
import EggikuSuwayomi
import Foundation
import Observation

nonisolated enum HomeProvider: String, CaseIterable, Sendable {
    case mangaDemon = "Manga Demon"
    case oneManga = "1Manga.co"
    case atsumaru = "Atsumaru"
    case asuraScans = "Asura Scans"

    func matches(in sources: [ServerSource]) -> [ServerSource] {
        sources.filter {
            !$0.isAdult && $0.language.lowercased() == "en" &&
                $0.name.caseInsensitiveCompare(rawValue) == .orderedSame
        }
    }
}

/// Your Suwayomi server: who's signed in, and which of its sources you use.
@Observable
final class HomeServer {
    private(set) var address = ""
    private(set) var username = ""
    private(set) var isSignedIn = false
    private(set) var isWorking = false
    private(set) var sources: [ServerSource] = []
    private(set) var chosen: Set<String> = []
    private(set) var problem: String?

    @ObservationIgnored private let registry: SourceRegistry
    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let connect: (String, URL, String, String) -> HomeConnection
    @ObservationIgnored private var server: SuwayomiServer?

    init(registry: SourceRegistry, secrets: any SecretStore, defaults: UserDefaults = .standard,
         connect: @escaping (String, URL, String, String) -> HomeConnection = { HomeConnection(profile: $0, address: $1, username: $2, password: $3) }) {
        self.registry = registry
        self.secrets = secrets
        self.defaults = defaults
        self.connect = connect
        address = defaults.string(forKey: "home.address") ?? ""
        username = defaults.string(forKey: "home.username") ?? ""
        guard defaults.bool(forKey: "home.signedIn"), let url = ServerAddress.parse(address), !username.isEmpty, let password = secrets.read("home-server") else { return }
        sources = defaults.data(forKey: "home.sources").flatMap { try? JSONDecoder().decode([ServerSource].self, from: $0) } ?? []
        use(connect(profile(url, username), url, username, password))
    }

    /// A private code per account. Signing in again gives the same one, so your library still matches.
    private func profile(_ url: URL, _ username: String) -> String {
        var known = defaults.dictionary(forKey: "home.profiles") as? [String: String] ?? [:]
        let account = "\(url.absoluteString)|\(username)"
        if let profile = known[account] { return profile }
        let profile = UUID().uuidString.lowercased()
        known[account] = profile
        defaults.set(known, forKey: "home.profiles")
        return profile
    }

    private func use(_ connection: HomeConnection) {
        HomeAccess.shared.use(connection)
        server = SuwayomiServer(profile: connection.profile, transport: connection)
        chosen = Set(defaults.stringArray(forKey: "home.chosen.\(connection.profile)") ?? [])
        isSignedIn = true
        publish()
    }

    private func publish() {
        guard let server else { registry.home = []; return }
        registry.home = sources.filter { chosen.contains($0.id) && !$0.isAdult }.map { SuwayomiSource($0, server: server) }
    }

    func signIn(address text: String, username: String, password: String) async {
        guard !isWorking else { return }
        problem = nil
        guard let url = ServerAddress.parse(text) else { problem = "Enter an https address, like manga.example.com."; return }
        guard !username.isEmpty, !password.isEmpty else { problem = "Enter your username and password."; return }
        isWorking = true
        defer { isWorking = false }
        let account = profile(url, username)
        // A server that answers without a sign-in is open to anyone who finds it.
        let stranger = connect(account, url, "", "")
        defer { stranger.close() }
        do {
            _ = try await SuwayomiServer(profile: account, transport: stranger).sources()
            problem = "This server lets anyone in. Turn on its own sign-in first, then try again."
            return
        } catch SourceError.blocked {
        } catch { problem = Self.explain(error); return }
        let connection = connect(account, url, username, password)
        do {
            let found = try await SuwayomiServer(profile: account, transport: connection).sources()
            guard secrets.save(password, "home-server") else {
                connection.close()
                problem = "iPhone couldn't keep the password safely, so you weren't signed in."
                return
            }
            await forgetPictures()
            address = url.absoluteString
            self.username = username
            defaults.set(address, forKey: "home.address")
            defaults.set(username, forKey: "home.username")
            defaults.set(true, forKey: "home.signedIn")
            keep(found)
            use(connection)
        } catch {
            connection.close()
            problem = (error as? SourceError) == .blocked ? "That username or password wasn't accepted." : Self.explain(error)
        }
    }

    func signOut() async {
        // Kept separately, so you stay signed out even if the keychain refuses to delete.
        defaults.set(false, forKey: "home.signedIn")
        if !secrets.save(nil, "home-server") { problem = "iPhone couldn't delete the saved password. You're signed out and it won't be used." }
        HomeAccess.shared.use(nil)
        server = nil
        isSignedIn = false
        sources = []
        chosen = []
        defaults.removeObject(forKey: "home.sources")
        publish()
        await forgetPictures()
    }

    func reload() async {
        guard let server, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let found = try await server.sources()
            // You may have signed out while it was answering.
            guard self.server?.profile == server.profile else { return }
            keep(found)
            publish()
            problem = nil
        } catch is CancellationError {
        } catch { problem = (error as? SourceError) == .blocked ? "Your server asked you to sign in again." : Self.explain(error) }
    }

    func choose(_ source: ServerSource, _ on: Bool) {
        guard let server, !source.isAdult else { return }
        if on { chosen.insert(source.id) } else { chosen.remove(source.id) }
        defaults.set(chosen.sorted(), forKey: "home.chosen.\(server.profile)")
        publish()
    }

    private func keep(_ found: [ServerSource]) {
        sources = found
        defaults.set(try? JSONEncoder().encode(found), forKey: "home.sources")
    }

    private func forgetPictures() async {
        CoverMemory.clear()
        await ImageLoader.shared.forgetHome()
    }

    private static func explain(_ error: any Error) -> String {
        switch error as? SourceError {
        case .offline: "You're offline."
        case .notFound, .badResponse: "That address doesn't look like a Suwayomi server."
        case .blocked: "The server refused the request."
        default: "The server couldn't be reached."
        }
    }
}
