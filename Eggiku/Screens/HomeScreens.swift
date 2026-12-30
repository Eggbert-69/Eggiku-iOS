import EggikuBackup
import EggikuSuwayomi
import SwiftUI
import UniformTypeIdentifiers

/// Signs in to your own Suwayomi server and picks which of its sources to use.
struct HomeServerScreen: View {
    @Environment(HomeServer.self) private var server
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""

    var body: some View {
        NavigationStack {
            Form {
                if server.isSignedIn { signedIn } else { signIn }
                if let problem = server.problem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
            }
            .navigationTitle("Home server").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .onAppear { (address, username) = (server.address, server.username) }
    }

    @ViewBuilder private var signIn: some View {
        Section {
            TextField("Address", text: $address, prompt: Text(verbatim: "manga.example.com"))
                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            TextField("Username", text: $username).textContentType(.username).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("Password", text: $password).textContentType(.password)
        } footer: {
            Text("Your Suwayomi server needs an https address and its own sign-in, set to basic authentication. The password stays in this iPhone's keychain.")
        }
        Section {
            Button {
                Task {
                    await server.signIn(address: address, username: username, password: password)
                    if server.isSignedIn { password = "" }
                }
            } label: { WorkingLabel("Sign in", isWorking: server.isWorking) }
            .disabled(server.isWorking || address.isEmpty || username.isEmpty || password.isEmpty)
        }
    }

    @ViewBuilder private var signedIn: some View {
        let usable = server.sources.filter { !$0.isAdult }, adult = server.sources.count - usable.count
        Section {
            LabeledContent("Address", value: server.address)
            LabeledContent("Username", value: server.username)
        }
        Section {
            ForEach(usable) { source in
                Toggle(isOn: Binding(get: { server.chosen.contains(source.id) }, set: { server.choose(source, $0) })) {
                    Text(source.name)
                    Text(Locale.current.localizedString(forIdentifier: source.language) ?? source.language)
                }
                .tint(.green)
            }
            if usable.isEmpty { Text("Your server has no sources to use yet.").foregroundStyle(.secondary) }
        } header: { Text("Sources to use") } footer: {
            if adult > 0 { Text("\(adult) adult \(adult == 1 ? "source isn't" : "sources aren't") shown.") }
        }
        Section {
            Button { Task { await server.reload() } } label: { WorkingLabel("Check for new sources", isWorking: server.isWorking) }.disabled(server.isWorking)
            Button("Sign out", role: .destructive) { Task { await server.signOut() } }
        } footer: { Text("Signing out keeps your library and progress. Downloads from this server open again when you sign back in.") }
    }
}

struct SyncScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(SyncStore.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var key = ""

    var body: some View {
        NavigationStack {
            Form {
                if sync.isOn, !sync.needsKey { status } else { setUp }
                if let problem = sync.problem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
                if sync.isOn, !sync.needsKey { series }
            }
            .navigationTitle("Sync with Eggiku").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .onAppear { address = sync.address }
        .task { await sync.load() }
    }

    @ViewBuilder private var setUp: some View {
        if sync.needsKey {
            Section { Label("Enter your API key again. Keys stay on the iPhone they were entered on, so nothing syncs here until you do.", systemImage: "key") }
        }
        Section {
            TextField("Address", text: $address, prompt: Text(verbatim: "sync.example.com"))
                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("API key", text: $key, prompt: sync.hasKey ? Text("Saved") : nil)
        } footer: {
            Text("Uses your own SyncYomi server. The key stays in this iPhone's keychain.")
        }
        Section {
            Button { Task { await sync.turnOn(address: address, key: key); if sync.isOn { key = "" } } } label: { WorkingLabel("Turn on", isWorking: sync.isSyncing) }
                .disabled(sync.isSyncing || address.isEmpty || (key.isEmpty && !sync.hasKey))
            if sync.needsKey { Button("Turn off", role: .destructive) { sync.turnOff() } }
            if sync.hasKey { Button("Forget API key", role: .destructive) { sync.turnOff(forgetKey: true) } }
        } footer: { Text("Turning this on syncs what you've read in every series it can, now and as you add more. It's a good idea to save a Library backup first.") }
    }

    @ViewBuilder private var status: some View {
        Section {
            LabeledContent("Server", value: sync.address)
            LabeledContent("Last sync") { if let date = sync.lastSync { Text(date, format: .relative(presentation: .named)) } else { Text("Not yet") } }
            Button { Task { await sync.sync(asked: true) } } label: { WorkingLabel("Sync now", isWorking: sync.isSyncing) }.disabled(sync.isSyncing || sync.candidates.isEmpty)
            Button("Turn off", role: .destructive) { sync.turnOff() }
        }
    }

    @ViewBuilder private var series: some View {
        let ready = sync.candidates.filter { sync.included.contains($0.series.id) && sync.notes[$0.series.id] == nil }.count
        let others = library.entries.count - sync.candidates.count
        Section {
            LabeledContent("Series syncing", value: ready, format: .number)
            if !waiting.isEmpty {
                NavigationLink { waitingList } label: { LabeledContent("Not syncing yet", value: waiting.count, format: .number) }
            }
            if others > 0 { LabeledContent("Can't sync", value: others, format: .number) }
        } footer: {
            Text("Every MangaDex series that isn't adult syncs by itself, including ones you add later. Other sources can't sync yet. Sync shares what you've read, and never adds or removes series on either phone.")
        }
    }

    private var waiting: [LibraryEntry] { sync.candidates.filter { sync.notes[$0.series.id] != nil } }

    private var waitingList: some View {
        List(waiting) { entry in
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.series.title)
                Text(sync.notes[entry.series.id] ?? "").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Not syncing yet").navigationBarTitleDisplayMode(.inline)
    }

}

struct RestoreScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var restore = BackupRestore()
    @State private var warning: BackupChoices.Title?
    @State private var confirmingAll = false
    @State private var confirmingBackupOnly = false
    @State private var unratedOnly = false
    @State private var picksFile = false
    @State private var filter = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picksFile = true } label: { WorkingLabel("Choose backup", isWorking: restore.isReading) }.disabled(restore.isReading || restore.isRestoring)
                } footer: {
                    Text("Choose a backup made by Eggiku for Android. It brings your series, categories, progress, reading times and star ratings. Settings and downloads aren't restored, and the file isn't changed.")
                }
                if let problem = restore.problem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
                if !restore.results.isEmpty { progress }
                if let choices = restore.choices, !choices.timed.isEmpty {
                    Section {
                        Button { Task { await restore.bringReadingOnly(into: library) } } label: { WorkingLabel("Only bring in reading times", isWorking: false) }
                            .disabled(restore.isRestoring)
                        if let count = restore.broughtCount {
                            Label(count == 0 ? "Nothing new to add" : "Added to \(count) series", systemImage: "checkmark.circle")
                        }
                    } footer: {
                        Text("For series already on this iPhone. Adds times, dates and your star ratings from Android, and changes nothing else. Doing it twice doesn't add them again.")
                    }
                }
                if let choices = restore.choices { list(choices); skipped(choices) }
            }
            .searchable(text: $filter, prompt: "Find a series")
            .navigationTitle("Restore from Android").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.disabled(restore.isRestoring) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Restore \(restore.picked.count)") {
                        Task {
                            await restore.restorePicked(into: library)
                            await library.fetchMissing()
                        }
                    }
                        .disabled(restore.picked.isEmpty || restore.isRestoring)
                }
            }
        }
        .interactiveDismissDisabled(restore.isRestoring)
        .alert(item: $warning) { title in
            Alert(
                title: Text("Select this unrated series?"),
                message: Text("\(title.catalog.name) gives no age rating for “\(title.title)”. It may contain adult content. Only this series will be selected."),
                primaryButton: .default(Text("Select this series")) { restore.confirmUnrated(title.id) },
                secondaryButton: .cancel()
            )
        }
        // Android's file type isn't known here, so any file can be chosen and is then checked.
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result {
                unratedOnly = false
                filter = ""
                Task { await restore.open(url) }
            }
        }
    }

    private var progress: some View {
        Section {
            LabeledContent("Restored", value: restore.restoredCount, format: .number)
            let blocked = restore.backupOnlyIDs
            if !blocked.isEmpty {
                Text("1Manga.co blocked live checks. Retry with Restore or save the selected entries from Android.")
                Button("Import from backup only (\(blocked.count))") { confirmingBackupOnly = true }
                    .disabled(restore.isRestoring || restore.isReading)
                    .alert("Import without live checks?", isPresented: $confirmingBackupOnly) {
                        Button("Import \(blocked.count) now") {
                            Task { await restore.importBackupOnly(blocked, into: library) }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This saves selected 1Manga.co titles, categories and progress, including selections hidden by search. Android adult tags are excluded. Ratings could not be verified and adult content may be present. Covers and chapters may be unavailable.")
                    }
            }
            if !restore.unrated.isEmpty {
                Toggle("Unrated only (\(restore.unrated.count))", isOn: $unratedOnly)
                let count = restore.pendingUnrated.count
                if count > 0 {
                    Button("Accept all unrated (\(count))") { confirmingAll = true }
                        .disabled(restore.isRestoring || restore.isReading)
                        .alert("Accept all unrated matches?", isPresented: $confirmingAll) {
                            Button("Accept all (\(count))") { restore.confirmAllUnrated() }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("These \(count) matches have no age rating and may contain adult content. This includes matches hidden by search. Adult tags still block restore. Tap Restore afterward to import your selection.")
                        }
                }
            }
            if library.awaitingChapters > 0 { LabeledContent("Chapter lists to get", value: library.awaitingChapters, format: .number) }
        } footer: {
            if library.awaitingChapters > 0 { Text("You can close this and start reading. The rest load while Eggiku is open.") }
        }
    }

    private func list(_ choices: BackupChoices) -> some View {
        let shown = choices.titles.filter { item in
            (!unratedOnly || restore.unrated.isEmpty || restore.unrated.contains(item.id)) &&
                (filter.isEmpty || item.title.localizedCaseInsensitiveContains(filter))
        }
        let open = shown.map(\.id).filter { restore.canSelectAll($0) }
        let allPicked = restore.picked.isSuperset(of: open)
        return Section {
            ForEach(shown) { title in
                Toggle(isOn: Binding(get: { restore.picked.contains(title.id) }, set: { on in
                    if on && restore.unrated.contains(title.id) { warning = title }
                    else { restore.pick([title.id], on) }
                })) {
                    Text(title.title)
                    switch restore.results[title.id] {
                    case nil: Text("\(title.catalog.name) · \(title.readCount) of \(title.chapters.count) chapters read")
                    case .waiting: Text("Waiting")
                    case .working: Text("Checking with \(title.catalog.name)")
                    case .restored: Text("Restored")
                    case .needsReview:
                        if restore.picked.contains(title.id) { Text("\(title.catalog.name) · Unrated · Selected") }
                        else { Text("\(title.catalog.name) · Unrated · Select to review") }
                    case .skipped(let reason): Text("Skipped: \(reason)")
                    }
                }
                .tint(.green)
                .disabled(restore.isRestoring || restore.results[title.id] == .restored || restore.excluded.contains(title.id))
            }
            if choices.titles.isEmpty { Text("Nothing here could be matched safely.").foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text("\(shown.count) from supported sources")
                Spacer()
                if !open.isEmpty { Button(allPicked ? "Select none" : "Select all") { restore.pick(allPicked ? shown.map(\.id) : open, !allPicked) }.disabled(restore.isRestoring) }
            }
        } footer: {
            Text("Restore checks each title with its original source. Adult titles are skipped. Select unrated matches individually or accept them all, then tap Restore again.")
        }
    }

    private func skipped(_ choices: BackupChoices) -> some View {
        Section("Left out") {
            LabeledContent("Source has no name", value: choices.unnamedSource, format: .number)
            if choices.missingSources.isEmpty {
                LabeledContent("Unsupported sources", value: choices.otherSource, format: .number)
            } else {
                DisclosureGroup {
                    ForEach(choices.missingSources) { LabeledContent($0.name, value: $0.count, format: .number) }
                } label: { LabeledContent("Unsupported sources", value: choices.otherSource, format: .number) }
            }
            LabeledContent("Adult", value: choices.adult, format: .number)
            LabeledContent("Not in your library", value: choices.notInLibrary, format: .number)
            LabeledContent("Couldn't be read", value: choices.unreadable, format: .number)
        }
    }
}
