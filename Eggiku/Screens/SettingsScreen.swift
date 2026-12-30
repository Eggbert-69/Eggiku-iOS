import SwiftUI

struct SettingsScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    @Environment(\.dismiss) private var dismiss
    @Environment(DownloadStore.self) private var downloads
    @Environment(HomeServer.self) private var server
    @Environment(SyncStore.self) private var sync
    @Environment(ChapterAlerts.self) private var alerts
    private enum Sheet: String, Identifiable { case time, server, sync, backup, restore, downloads; var id: String { rawValue } }
    @State private var sheet: Sheet?
    @State private var hidesRefusal = false

    /// Closes up slightly when Glass and Reading wouldn't otherwise end above the crease.
    private var tight: Bool { pose.kind == .unfolded && pose.roomAboveCrease < 420 }

    var body: some View {
        @Bindable var settings = settings
        let row: CGFloat = tight ? 44 : 54
        ScrollView {
            VStack(spacing: 12) {
                VStack(spacing: 12) {
                    glass
                    VStack(spacing: 0) {
                        SectionTitle(title: "Reading")
                        Group26 {
                            SettingRow(title: "Side margins, folded", height: row) { MarginMenu(value: $settings.foldedMargin) }
                            RowLine()
                            SettingRow(title: "Side margins, unfolded", height: row) { MarginMenu(value: $settings.unfoldedMargin) }
                            RowLine()
                            SettingRow(title: "Pause reading time after", height: row) {
                                Menu {
                                    Picker("Pause reading time after", selection: $settings.idleMinutes) {
                                        ForEach([2, 5, 10, 0], id: \.self) { Text($0 == 0 ? "Off" : "\($0) minutes").tag($0) }
                                    }
                                } label: { Text(settings.idleMinutes == 0 ? "Off" : "\(settings.idleMinutes) minutes") }
                            }
                            RowLine()
                            SettingRow(title: "Keep screen on", height: row) {
                                Toggle("Keep screen on", isOn: $settings.keepScreenOn).labelsHidden().tint(.green)
                            }
                        }
                    }
                }
                .frame(minHeight: pose.kind == .unfolded ? max(0, pose.lowerStart + 4 - max(20, pose.insets.top) - 52) : nil, alignment: .top)
                VStack(spacing: 0) {
                    SectionTitle(title: "Home")
                    Group26 {
                        link("Reading time", "", .time)
                        RowLine()
                        link("Home server", server.isSignedIn ? "Signed in" : "Not set up", .server)
                        RowLine()
                        link("Sync with Eggiku", sync.needsKey ? "Needs your key" : sync.isOn ? "On" : sync.hasKey ? "Off" : "Not set up", .sync)
                        RowLine()
                        link("Library backup", "", .backup)
                        RowLine()
                        link("Restore from Android", "", .restore)
                        RowLine()
                        link("Downloads", downloadSummary, .downloads)
                        RowLine()
                        SettingRow(title: "New chapter alerts") {
                            Toggle("New chapter alerts", isOn: Binding(get: { alerts.isOn }, set: { on in Task { await alerts.turn(on) } })).labelsHidden().tint(.green)
                        }
                        RowLine()
                        if let status = Signing.status {
                            SettingRow(title: "App signing") { Text(status) }
                            RowLine()
                        }
                        SettingRow(title: "Version") { Text(Signing.version) }
                    }
                }
            }
            .padding(.horizontal, pose.side).padding(.bottom, 24)
            .alert("Notifications are off", isPresented: Binding(get: { alerts.isRefused && !hidesRefusal }, set: { if !$0 { hidesRefusal = true } })) {
                Button("OK") {}
            } message: { Text("Turn on notifications for Eggiku in iPhone Settings, then try again.") }
            .onChange(of: alerts.isRefused) { hidesRefusal = false }
        }
        .scrollIndicators(.hidden)
        #if DEBUG
        .task {
            guard let screen = Demo.screen, screen.hasPrefix("settings-") else { return }
            try? await Task.sleep(for: .seconds(1))
            sheet = Sheet(rawValue: String(screen.dropFirst(9)))
        }
        #endif
        .sheet(item: $sheet) { sheet in
            Group {
                switch sheet {
                case .time: ReadingTimeScreen()
                case .server: HomeServerScreen()
                case .sync: SyncScreen()
                case .backup: BackupScreen()
                case .restore: RestoreScreen()
                case .downloads: DownloadsScreen()
                }
            }
            .modifier(Themed())
        }
        .topBar {
            PageTitle(title: "Settings", symbol: "xmark", buttonTitle: "Close settings") { dismiss() }
                .padding(.horizontal, pose.side).padding(.bottom, 8).padding(.top, pose.insets.top > 20 ? 0 : 20 - pose.insets.top)
        }
    }

    private func link(_ title: LocalizedStringKey, _ value: String, _ opens: Sheet) -> some View {
        Button { sheet = opens } label: {
            SettingRow(title: title) { Text(value); Image(systemName: "chevron.right").font(.footnote.weight(.semibold)) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var downloadSummary: String {
        let count = downloads.saved.count
        guard count > 0 else { return "None" }
        return "\(count) \(count == 1 ? "chapter" : "chapters"), \(downloads.totalBytes.formatted(.byteCount(style: .file)))"
    }

    private var glass: some View {
        let size: CGFloat = pose.kind == .folded ? 44 : 58
        return VStack(spacing: 0) {
            SectionTitle(title: "Glass")
            Group26 {
                HStack(spacing: 0) {
                    ForEach(GlassColor.allCases) { color in
                        Button { settings.glass = color } label: {
                            VStack(spacing: 10) {
                                Circle().fill(color.palette.dot)
                                    .overlay(Circle().fill(RadialGradient(colors: [.white.opacity(0.55), .clear], center: UnitPoint(x: 0.34, y: 0.26), startRadius: 0, endRadius: size * 0.5)))
                                    .frame(width: size, height: size)
                                    .padding(4)
                                    .overlay(Circle().strokeBorder(palette.ink, lineWidth: 2.5).opacity(settings.glass == color ? 1 : 0))
                                Text(color.label).font(.footnote.weight(.medium)).foregroundStyle(palette.ink)
                            }
                            .frame(maxWidth: .infinity).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(settings.glass == color ? .isSelected : [])
                    }
                }
                .padding(.vertical, tight ? 8 : 14).padding(.horizontal, 10)
            }
        }
        .sensoryFeedback(.selection, trigger: settings.glass)
    }
}

struct MarginMenu: View {
    @Binding var value: Double

    var body: some View {
        Menu {
            Picker("Side margins", selection: Binding(get: { Int(value.rounded()) }, set: { value = Double($0) })) {
                ForEach([0, 15, 30, 45, 60, 90], id: \.self) { Text($0 == 0 ? "None" : "\($0) points").tag($0) }
            }
        } label: {
            Text(value < 1 ? "None" : "\(Int(value.rounded())) points").contentTransition(.numericText())
        }
    }
}

/// Reads the version, and the real expiry date from the certificate this copy was signed with.
enum Signing {
    static let expires: Date? = {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
              let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any]
        else { return nil }
        return plist["ExpirationDate"] as? Date
    }()

    /// Nothing to show when Apple signs the app, as with TestFlight.
    static var status: String? {
        guard let expires else { return nil }
        let days = Calendar.current.dateComponents([.day], from: .now, to: expires).day ?? 0
        return expires < .now ? "Expired" : days == 0 ? "Expires today" : days == 1 ? "1 day left" : "\(days) days left"
    }

    static let version: String = {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "") (\(info["CFBundleVersion"] as? String ?? ""))"
    }()
}
