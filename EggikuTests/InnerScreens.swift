import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Eggiku

/// Draws each screen at the inner display's size, for comparing with the design.
/// This checks layout only. It isn't the real display, and nothing folds.
@MainActor @Suite(.serialized) struct InnerScreens {
    private static let portrait = CGSize(width: 669, height: 951)

    @Test(arguments: ["library", "select", "search", "categories", "sort", "scrolled", "series", "about", "source", "reader", "end", "options", "new", "history", "historylog", "historypage", "historyplain", "historylong", "historydone", "browse", "settings"])
    func open(screen: String) async throws { try await draw(screen, size: Self.portrait, name: "inner-\(screen)") }

    /// Every line in Settings that opens something.
    @Test(arguments: ["time", "server", "sync", "backup", "restore", "downloads"])
    func sheets(sheet: String) async throws {
        try await draw("settings-\(sheet)", size: Self.portrait, name: "inner-settings-\(sheet)")
        try await draw("settings-\(sheet)", size: CGSize(width: 466, height: 678), name: "folded-settings-\(sheet)")
    }

    @Test(arguments: ["library", "scrolled", "series", "reader", "historylog", "historypage"])
    func sideways(screen: String) async throws {
        try await draw(screen, size: CGSize(width: Self.portrait.height, height: Self.portrait.width), name: "wide-\(screen)")
    }

    /// The three History screens folded, in the two glass colors furthest apart.
    @Test(arguments: [GlassColor.black, .grey])
    func history(glass: GlassColor) async throws {
        for screen in ["history", "historylog", "historypage", "historyplain", "historylong", "historydone", "emptyhistory"] {
            try await draw(screen, size: CGSize(width: 466, height: 678), name: "folded-\(screen)-\(glass.rawValue)", glass: glass, folded: true)
            if glass == .grey { try await draw(screen, size: Self.portrait, name: "inner-\(screen)-grey", glass: glass) }
        }
    }

    @Test(arguments: [GlassColor.grey, .red, .purple, .green])
    func colors(glass: GlassColor) async throws {
        for screen in ["library", "series", "reader", "options", "new", "history", "browse", "settings"] {
            try await draw(screen, size: Self.portrait, name: "inner-\(screen)-\(glass.rawValue)", glass: glass)
        }
    }

    private func draw(_ screen: String, size: CGSize, name: String, glass: GlassColor = .black, folded: Bool = false) async throws {
        guard let folder = ProcessInfo.processInfo.environment["EGGIKU_SHOTS"] else { return }
        Demo.forced = screen
        Demo.forcedGlass = glass
        defer { Demo.forced = nil; Demo.forcedGlass = nil }
        let library = Demo.library()
        let downloads = DownloadStore(folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), sources: library.sources)
        let home = Demo.home(library)
        let host = UIHostingController(rootView: RootView().environment(Demo.settings()).environment(library).environment(downloads).environment(home.server).environment(home.sync).environment(ChapterAlerts(defaults: UserDefaults(suiteName: "demo")!)))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: size)
        window.traitOverrides.horizontalSizeClass = folded ? .compact : .regular
        window.traitOverrides.verticalSizeClass = .regular
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try await Task.sleep(for: .seconds(["options", "about", "end", "categories", "sort"].contains(screen) || screen.hasPrefix("settings-") || screen.hasPrefix("history") ? 5 : 3.5))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            window.drawHierarchy(in: CGRect(origin: .zero, size: size), afterScreenUpdates: true)
        }
        try #require(image.pngData()).write(to: URL(filePath: folder).appending(path: "\(name).png"))
    }
}
