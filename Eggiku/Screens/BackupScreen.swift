import SwiftUI
import UniformTypeIdentifiers

/// Saves the library to a file, and brings one back.
struct BackupScreen: View {
    @Environment(LibraryStore.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var document: BackupDocument?
    @State private var saves = false
    @State private var opens = false
    @State private var isWorking = false
    @State private var found: LibraryBackup?
    @State private var message: String?
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button { Task { await make() } } label: { WorkingLabel("Save a backup", isWorking: isWorking) }
                        .disabled(isWorking || library.entries.isEmpty)
                } footer: {
                    Text("Saves your series, categories and reading progress to a file. Downloads, My files comics and sign-ins aren't included.")
                }
                Section {
                    Button("Restore a backup") { opens = true }.disabled(isWorking)
                } footer: {
                    Text("Adds to what's already here. Newer progress is kept, and nothing is removed.")
                }
                if let message { Section { Label(message, systemImage: "checkmark.circle") } }
                if let problem { Section { Label(problem, systemImage: "exclamationmark.triangle") } }
            }
            .navigationTitle("Library backup").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { dismiss() }.disabled(isWorking) } }
        }
        .interactiveDismissDisabled(isWorking)
        // One view can only show one of these at a time, so they're on separate views.
        .background {
            Color.clear.fileExporter(isPresented: $saves, document: document, contentType: .json, defaultFilename: "Eggiku backup \(Date.now.formatted(.iso8601.year().month().day()))") { result in
                switch result {
                case .success: message = "Backup saved"
                case .failure: problem = "The backup couldn't be saved."
                }
                document = nil
            }
        }
        .background {
            Color.clear.fileImporter(isPresented: $opens, allowedContentTypes: [.json, .data]) { result in
                if case .success(let url) = result { Task { await open(url) } }
            }
        }
        .alert("Restore this backup?", isPresented: Binding(get: { found != nil }, set: { if !$0 { found = nil } }), presenting: found) { backup in
            Button("Cancel", role: .cancel) {}
            Button("Restore") { Task { await restore(backup) } }
        } message: { backup in
            Text("\(backup.items.count) series, saved \(backup.madeAt.formatted(date: .abbreviated, time: .shortened)).")
        }
    }

    private func make() async {
        (message, problem, isWorking) = (nil, nil, true)
        defer { isWorking = false }
        do {
            document = BackupDocument(data: try await library.makeBackup().data())
            saves = true
        } catch { problem = "Some of your library couldn't be read, so no backup was made. Nothing was changed." }
    }

    private func open(_ url: URL) async {
        (message, problem, isWorking) = (nil, nil, true)
        defer { isWorking = false }
        do { found = try await LibraryBackup.read(url) } catch LibraryBackup.Failure.tooNew {
            problem = "This backup was made by a newer Eggiku. Update the app first."
        } catch { problem = "This isn't an Eggiku library backup. Nothing was changed." }
    }

    private func restore(_ backup: LibraryBackup) async {
        isWorking = true
        defer { isWorking = false }
        if await library.restore(backup) {
            message = "\(backup.items.count) series restored"
        } else { problem = "Some of the backup couldn't be saved. You can try again." }
    }
}

struct WorkingLabel: View {
    var title: LocalizedStringKey
    var isWorking: Bool
    init(_ title: LocalizedStringKey, isWorking: Bool) { (self.title, self.isWorking) = (title, isWorking) }
    var body: some View { HStack { Text(title); Spacer(); if isWorking { ProgressView() } } }
}
