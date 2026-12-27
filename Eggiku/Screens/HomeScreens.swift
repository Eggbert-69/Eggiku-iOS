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
    @Environment(SyncStore.self) private var sync
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var key = ""
    @State private var checking: String?

    var body: some View {
        NavigationStack {
            Form {
                if sync.isOn { status } else { setUp }
                if let problem = sync.problem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
                if sync.isOn { series }
            }
            .navigationTitle("Sync with Eggiku").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() } } }
        }
        .onAppear { address = sync.address }
        .task { await sync.load() }
    }

    @ViewBuilder private var setUp: some View {
        Section {
            TextField("Address", text: $address, prompt: Text(verbatim: "sync.example.com"))
                .keyboardType(.URL).textContentType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            SecureField("API key", text: $key, prompt: sync.hasKey ? Text("Saved") : nil)
        } footer: {
            Text("Uses your own SyncYomi server. Try it with a test library first. The key stays in this iPhone's keychain.")
        }
        Section {
            Button { Task { await sync.turnOn(address: address, key: key); if sync.isOn { key = "" } } } label: { WorkingLabel("Turn on", isWorking: sync.isSyncing) }
                .disabled(sync.isSyncing || address.isEmpty || (key.isEmpty && !sync.hasKey))
            if sync.hasKey { Button("Forget API key", role: .destructive) { sync.turnOff(forgetKey: true) } }
        } footer: { Text("Nothing syncs until you choose what to sync.") }
    }

    @ViewBuilder private var status: some View {
        Section {
            LabeledContent("Server", value: sync.address)
            LabeledContent("Last sync") { if let date = sync.lastSync { Text(date, format: .relative(presentation: .named)) } else { Text("Not yet") } }
            Button { Task { await sync.sync(asked: true) } } label: { WorkingLabel("Sync now", isWorking: sync.isSyncing) }.disabled(sync.isSyncing || (sync.chosen.isEmpty && !sync.syncsAll))
            Button("Turn off", role: .destructive) { sync.turnOff() }
        }
    }

    private var series: some View {
        Section {
            Toggle("Sync whole library", isOn: Binding(get: { sync.syncsAll }, set: { on in Task { await sync.chooseAll(on) } }))
                .tint(.green).disabled(sync.isSyncing || sync.candidates.isEmpty)
            if sync.syncsAll {
                LabeledContent("Series syncing", value: sync.chosen.count - sync.notes.count, format: .number)
                if !sync.notes.isEmpty {
                    NavigationLink { waiting } label: { LabeledContent("Not syncing yet", value: sync.notes.count, format: .number) }
                }
            } else if !sync.candidates.isEmpty {
                NavigationLink { picker } label: { LabeledContent("Choose series", value: sync.chosen.count, format: .number) }
            }
            if sync.candidates.isEmpty { Text("Add a MangaDex series to your library first.").foregroundStyle(.secondary) }
        } footer: {
            Text("Shares what you've read in MangaDex series, and includes ones you add later. It never adds or removes series on either phone.")
        }
    }

    private var waiting: some View {
        List(sync.candidates.filter { sync.notes[$0.series.id] != nil }) { entry in
            VStack(alignment: .leading) {
                Text(entry.series.title)
                Text(sync.notes[entry.series.id] ?? "").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Not syncing yet").navigationBarTitleDisplayMode(.inline)
    }

    private var picker: some View {
        Form {
            ForEach(sync.candidates) { entry in
                let id = entry.series.id
                Toggle(isOn: Binding(get: { sync.chosen.contains(id) }, set: { on in
                    checking = id
                    Task { await sync.choose(id, on); checking = nil }
                })) {
                    Text(entry.series.title)
                    if let note = sync.notes[id] { Text(note) }
                }
                .tint(.green).disabled(checking != nil)
            }
            if let problem = sync.problem { Label(problem, systemImage: "exclamationmark.triangle") }
        }
        .navigationTitle("Choose series").navigationBarTitleDisplayMode(.inline)
    }
}

struct RestoreScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var restore = BackupRestore()
    @State private var picksFile = false
    @State private var filter = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { picksFile = true } label: { WorkingLabel("Choose backup", isWorking: restore.isReading) }.disabled(restore.isReading || restore.isRestoring)
                } footer: {
                    Text("Choose a backup made by Eggiku for Android. Settings and downloads aren't restored, and the file isn't changed.")
                }
                if let problem = restore.problem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
                if !restore.results.isEmpty { progress }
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
        // Android's file type isn't known here, so any file can be chosen and is then checked.
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.data, .item]) { result in
            if case .success(let url) = result { Task { await restore.open(url) } }
        }
    }

    private var progress: some View {
        Section {
            LabeledContent("Restored", value: restore.restoredCount, format: .number)
            if library.awaitingChapters > 0 { LabeledContent("Chapter lists to get", value: library.awaitingChapters, format: .number) }
        } footer: {
            if library.awaitingChapters > 0 { Text("You can close this and start reading. The rest load while Eggiku is open.") }
        }
    }

    private func list(_ choices: BackupChoices) -> some View {
        let shown = filter.isEmpty ? choices.titles : choices.titles.filter { $0.title.localizedCaseInsensitiveContains(filter) }
        let open = shown.map(\.id).filter { restore.results[$0] != .restored }
        let allPicked = restore.picked.isSuperset(of: open)
        return Section {
            ForEach(shown) { title in
                Toggle(isOn: Binding(get: { restore.picked.contains(title.id) }, set: { restore.pick([title.id], $0) })) {
                    Text(title.title)
                    switch restore.results[title.id] {
                    case nil: Text("\(title.readCount) of \(title.chapters.count) chapters read")
                    case .waiting: Text("Waiting")
                    case .working: Text("Checking with MangaDex")
                    case .restored: Text("Restored")
                    case .skipped(let reason): Text("Skipped: \(reason)")
                    }
                }
                .tint(.green)
                .disabled(restore.isRestoring || restore.results[title.id] == .restored)
            }
            if choices.titles.isEmpty { Text("Nothing here could be matched safely.").foregroundStyle(.secondary) }
        } header: {
            HStack {
                Text("\(choices.titles.count) matched on MangaDex")
                Spacer()
                if !open.isEmpty { Button(allPicked ? "Select none" : "Select all") { restore.pick(open, !allPicked) }.disabled(restore.isRestoring) }
            }
        } footer: {
            Text("Each is checked with MangaDex, and adult or unrated series are skipped.")
        }
    }

    private func skipped(_ choices: BackupChoices) -> some View {
        Section("Left out") {
            LabeledContent("Source has no name", value: choices.unnamedSource, format: .number)
            LabeledContent("Other sources", value: choices.otherSource, format: .number)
            LabeledContent("Adult", value: choices.adult, format: .number)
            LabeledContent("Not in your library", value: choices.notInLibrary, format: .number)
            LabeledContent("Couldn't be read", value: choices.unreadable, format: .number)
        }
    }
}
