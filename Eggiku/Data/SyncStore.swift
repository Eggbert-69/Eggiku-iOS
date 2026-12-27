import EggikuBackup
import EggikuFiles
import EggikuSourceAPI
import EggikuSync
import Foundation
import Observation

/// Keeps reading progress in step with Eggiku for Android through your own SyncYomi server.
/// Off until you set it up, then for your whole library or only the series you choose. Series themselves are never added or removed on
/// either side, because the older sync in Eggiku for Android can't tell a partial library from a deleted one.
@Observable
final class SyncStore {
    private nonisolated struct Saved: Codable, Sendable {
        var chosen: Set<String> = []
        /// Everything that can sync does, including series you add later. Missing in older files.
        var all: Bool?
        /// What both sides had after the last sync, by series and chapter.
        var agreed: [String: [String: SyncPlace]] = [:]
    }

    private(set) var isOn: Bool
    private(set) var address: String
    private(set) var hasKey: Bool
    private(set) var chosen: Set<String> = []
    private(set) var syncsAll = false
    /// Why a chosen series isn't syncing.
    private(set) var notes: [String: String] = [:]
    private(set) var lastSync: Date?
    private(set) var isSyncing = false
    private(set) var problem: String?

    @ObservationIgnored private let library: LibraryStore
    @ObservationIgnored private let files: SafeFiles
    @ObservationIgnored private let secrets: any SecretStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let transport: any HTTPTransport
    @ObservationIgnored private var saved = Saved()
    @ObservationIgnored private var isLoaded = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var nextTry = Date.distantPast
    @ObservationIgnored private var soon: Task<Void, Never>?
    /// Series read since the last sync.
    @ObservationIgnored private var changed: Set<String> = []
    /// Series MangaDex wouldn't confirm. They're asked about again the next time the app is opened.
    @ObservationIgnored private var refused: Set<String> = []

    init(library: LibraryStore, folder: URL, secrets: any SecretStore, defaults: UserDefaults = .standard, transport: any HTTPTransport = StrictTransport()) {
        self.library = library
        files = SafeFiles(folder: folder)
        self.secrets = secrets
        self.defaults = defaults
        self.transport = transport
        isOn = defaults.bool(forKey: "sync.on")
        address = defaults.string(forKey: "sync.address") ?? ""
        lastSync = defaults.object(forKey: "sync.last") as? Date
        hasKey = secrets.read("syncyomi") != nil
        library.onProgress = { [weak self] in self?.progressed($0) }
    }

    /// Returns false if your choices couldn't be read. Then nothing is synced or saved over them.
    @discardableResult
    func load() async -> Bool {
        if isLoaded { return true }
        do {
            let found = try await files.load(Saved.self, "sync.json") ?? Saved()
            if !isLoaded { (saved, chosen, syncsAll, isLoaded) = (found, found.chosen, found.all == true, true) }
            return true
        } catch {
            problem = "Your sync choices couldn't be read, so sync is paused. The file has been kept."
            return false
        }
    }

    private func save() async -> Bool {
        revision += 1
        do {
            try await files.save(saved, "sync.json", revision: revision)
            return true
        } catch {
            problem = "Your sync choices couldn't be saved."
            return false
        }
    }

    // MARK: Setting up

    private func client(_ url: URL, _ key: String) -> SyncYomiClient {
        var device = defaults.string(forKey: "sync.device") ?? ""
        if device.isEmpty {
            device = UUID().uuidString.lowercased()
            defaults.set(device, forKey: "sync.device")
        }
        return SyncYomiClient(address: url, key: key, deviceID: device, transport: transport)
    }

    /// Checks the server and turns sync on. Nothing is sent or received yet.
    func turnOn(address text: String, key: String) async {
        guard !isSyncing else { return }
        problem = nil
        guard let url = ServerAddress.parse(text) else { problem = "Enter an https address, like sync.example.com."; return }
        let entered = key.trimmingCharacters(in: .whitespacesAndNewlines), kept = secrets.read("syncyomi")
        let moved = address != url.absoluteString
        // A saved key only ever goes to the server it was entered for.
        guard let key = !entered.isEmpty ? entered : moved ? nil : kept else { problem = "Enter the API key for this server."; return }
        guard await load() else { return }
        isSyncing = true
        defer { isSyncing = false }
        do { try await client(url, key).check() } catch { problem = Self.explain(error); return }
        if moved || key != kept {
            // Choices made for one account say nothing about another.
            saved = Saved()
            chosen = []
            syncsAll = false
            refused = []
            notes = [:]
            guard await save() else { return }
        }
        guard secrets.save(key, "syncyomi") else { problem = "iPhone couldn't keep the key safely, so sync is still off."; return }
        address = url.absoluteString
        hasKey = true
        isOn = true
        failures = 0
        nextTry = .distantPast
        defaults.set(address, forKey: "sync.address")
        defaults.set(true, forKey: "sync.on")
    }

    func turnOff(forgetKey: Bool = false) {
        soon?.cancel()
        isOn = false
        defaults.set(false, forKey: "sync.on")
        if forgetKey, secrets.save(nil, "syncyomi") { hasKey = false }
    }

    /// Series that could be synced.
    var candidates: [LibraryEntry] { library.entries.filter { SafeSeries.isSafe($0.series) } }

    /// One switch for the whole library. Turning it off stops every series.
    func chooseAll(_ on: Bool) async {
        guard await load(), !isSyncing else { return }
        problem = nil
        saved.all = on
        syncsAll = on
        refused = []
        if !on {
            saved.chosen = []
            saved.agreed = [:]
            chosen = []
            notes = [:]
        }
        guard await save(), on else { return }
        await sync(asked: true)
    }

    /// Confirms anything that isn't syncing yet, all in one go.
    private func includeAll() async throws {
        let new = candidates.map(\.series.id).filter { !saved.chosen.contains($0) && !refused.contains($0) }
        guard !new.isEmpty, let source = library.sources.source(SafeSeries.sourceID) else { return }
        let safe = Set(try await source.series(ids: new).filter(SafeSeries.isSafe).map(\.id)).intersection(new)
        // You may have switched it off while MangaDex was answering.
        guard saved.all == true else { return }
        refused.formUnion(Set(new).subtracting(safe))
        saved.chosen.formUnion(safe)
        chosen = saved.chosen
        guard await save() else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Checks the rating again with MangaDex before a series can sync.
    func choose(_ id: String, _ on: Bool) async {
        guard await load() else { return }
        problem = nil
        if on {
            guard let source = library.sources.source(SafeSeries.sourceID) else { return }
            do {
                guard SafeSeries.isSafe(try await source.series(id: id)) else { problem = "MangaDex doesn't confirm this series as safe, so it won't sync."; return }
            } catch { problem = error.plainMessage; return }
            saved.chosen.insert(id)
        } else {
            saved.chosen.remove(id)
            // Choosing it again later starts fresh, so nothing old is mistaken for a change.
            saved.agreed[id] = nil
            notes[id] = nil
        }
        chosen = saved.chosen
        _ = await save()
    }

    // MARK: Syncing

    private func progressed(_ key: SeriesKey) {
        guard isOn, key.sourceID == SafeSeries.sourceID, chosen.contains(key.seriesID) else { return }
        changed.insert(key.seriesID)
        guard soon == nil else { return }
        soon = Task {
            try? await Task.sleep(for: .seconds(20))
            soon = nil
            guard !Task.isCancelled else { return }
            await sync(only: changed)
        }
    }

    /// Automatic tries wait longer after each failure. Yours always go ahead.
    /// `only` keeps the frequent syncs while you read down to the series you're reading.
    func sync(asked: Bool = false, only: Set<String>? = nil) async {
        guard isOn, !isSyncing, asked || nextTry <= .now else { return }
        guard let url = ServerAddress.parse(address), let key = secrets.read("syncyomi") else { return }
        isSyncing = true
        defer { isSyncing = false }
        await library.load()
        guard await load() else { return }
        problem = nil
        if saved.all == true, only == nil {
            // What's already confirmed still syncs if MangaDex can't be reached.
            do { try await includeAll() } catch { if saved.chosen.isEmpty { problem = "MangaDex couldn't be reached to check your series. Try again in a minute."; return } }
        }
        let entries = library.entries.filter { saved.chosen.contains($0.series.id) && SafeSeries.isSafe($0.series) && only?.contains($0.series.id) != false }
        guard !entries.isEmpty else { return }
        let sent = Set(entries.map(\.series.id)), before = changed
        do {
            try await exchange(entries, client(url, key))
            changed.subtract(before.intersection(sent))
            failures = 0
            nextTry = .distantPast
            lastSync = .now
            defaults.set(lastSync, forKey: "sync.last")
        } catch is CancellationError {
        } catch {
            failures += 1
            nextTry = .now.addingTimeInterval(min(3600, 60 * pow(2, Double(failures - 1))))
            problem = Self.explain(error)
        }
    }

    private func exchange(_ entries: [LibraryEntry], _ client: SyncYomiClient) async throws {
        try await client.check()
        let keys = Dictionary(uniqueKeysWithValues: entries.map { ($0.series.id, AndroidMangaDex.key(seriesID: $0.series.id)) })
        let answer = try await client.fetch(Set(keys.values))
        var sending: [String: (title: AndroidTitle, changes: [SyncChange])] = [:]
        var agreed = saved.agreed
        var waiting: [String: String] = [:]

        for entry in entries {
            let id = entry.series.id, key = keys[entry.series.id]!
            guard let title = answer.titles.first(where: { $0.key == key }) else {
                waiting[id] = agreed[id] == nil ? "Not in your synced Android library yet" : "No longer in your synced Android library"
                continue
            }
            guard title.favorite else { waiting[id] = "Removed from your library on Android"; continue }
            guard !AdultTags.found(in: title.genres) else { waiting[id] = "Marked as adult on Android"; continue }
            let shared = Dictionary(title.chapters.compactMap { chapter in AndroidMangaDex.chapterID(chapter.url).map { ($0, chapter) } },
                                    uniquingKeysWith: { $0.version >= $1.version ? $0 : $1 })
            let record = await library.record(for: entry.series)
            var places = agreed[id] ?? [:]
            var taking: [String: ReadMark] = [:]
            var changes: [SyncChange] = []
            for chapterID in Set(shared.keys).union(record.marks.keys) {
                let phone = record.marks[chapterID].map { SyncMark(place: SyncPlace(page: $0.page, finished: $0.finished), at: $0.updatedAt) }
                switch SyncRules.step(phone: phone, shared: shared[chapterID], agreed: places[chapterID]) {
                case .none, .wait: break
                case .same(let place): places[chapterID] = place
                case .take(let mark):
                    let count = record.chapters.first { $0.id == chapterID }?.pageCount ?? 0
                    taking[chapterID] = ReadMark(page: mark.place.page, pageCount: count, finished: mark.place.finished, updatedAt: mark.at)
                case .send(let mark, let version):
                    changes.append(SyncChange(chapterURL: shared[chapterID]!.url, mark: mark, version: version))
                }
            }
            // You may have turned this off while the server was answering.
            guard isOn, saved.chosen.contains(id) else { continue }
            for chapterID in await library.take(taking, over: record.marks, key: entry.id) {
                let mark = taking[chapterID]!
                places[chapterID] = SyncPlace(page: mark.page, finished: mark.finished)
            }
            agreed[id] = places
            if !changes.isEmpty { sending[key] = (title, changes) }
        }

        // You may have changed your choices meanwhile.
        saved.agreed = agreed.filter { saved.chosen.contains($0.key) }
        for entry in entries { notes[entry.series.id] = waiting[entry.series.id] }
        guard await save() else { throw CocoaError(.fileWriteUnknown) }
        sending = sending.filter { item in keys.contains { $0.value == item.key && saved.chosen.contains($0.key) } }
        guard isOn, !sending.isEmpty else { return }

        let result = try await client.push(sending)
        for (id, key) in keys {
            guard let sent = sending[key], saved.chosen.contains(id), !result.deletedTitles.contains(key) else { continue }
            let back = result.titles.first { $0.key == key }
            for change in sent.changes {
                guard let chapterID = AndroidMangaDex.chapterID(change.chapterURL) else { continue }
                // Counted as agreed only if the server really has it. Otherwise the next sync works it out again.
                if let back {
                    guard let there = back.chapters.first(where: { $0.url == change.chapterURL }), there.version == change.version,
                          SyncPlace(page: there.lastPageRead, finished: there.read) == change.mark.place else { continue }
                }
                saved.agreed[id, default: [:]][chapterID] = change.mark.place
            }
        }
        guard await save() else { throw CocoaError(.fileWriteUnknown) }
    }

    private static func explain(_ error: any Error) -> String {
        switch error {
        case SyncProblem.signIn: "The server didn't accept your API key."
        case SyncProblem.unsupported: "This server can't safely sync just a few series, so nothing was changed. It needs SyncYomi 1.9 or newer."
        case SourceError.offline: "You're offline. Your progress is saved here and will sync later."
        case is CocoaError: "Your sync choices couldn't be saved."
        default: "The server couldn't be reached. Your progress is saved here and will sync later."
        }
    }
}
