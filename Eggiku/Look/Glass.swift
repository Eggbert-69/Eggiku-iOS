import SwiftUI

/// The five glass colors. Only grey is light.
nonisolated enum GlassColor: String, CaseIterable, Identifiable, Codable, Sendable {
    case grey, black, red, purple, green
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
    var scheme: ColorScheme { self == .grey ? .light : .dark }

    var palette: Palette {
        switch self {
        case .grey: Palette(
            background: .hex(0xb4b9c1), glow: .hex(0xf1f2f4), ink: .hex(0x15171a), sub: .hex(0x41464e),
            row: .hex(0xffffff, 0.5), panel: .hex(0xeceef1, 0.8), button: .hex(0x15171a), buttonInk: .white,
            fill: .hex(0x14181e, 0.14), dot: .hex(0xc4c8cf))
        case .black: Palette(
            background: .black, glow: .hex(0x222327), ink: .white, sub: .hex(0xb9bbc1),
            row: .hex(0x3a3b41, 0.6), panel: .hex(0x1a1b1e, 0.8), button: .white, buttonInk: .black,
            fill: .hex(0xffffff, 0.2), dot: .hex(0x1b1c1f))
        case .red: Palette(
            background: .hex(0x38060b), glow: .hex(0x8a1822), ink: .hex(0xfff6f6), sub: .hex(0xf3c3c6),
            row: .hex(0xaa2834, 0.55), panel: .hex(0x621019, 0.82), button: .hex(0xfff0f0), buttonInk: .hex(0x5a0a12),
            fill: .hex(0xffdcdc, 0.24), dot: .hex(0xc22a38))
        case .purple: Palette(
            background: .hex(0x1c0f3d), glow: .hex(0x5431a3), ink: .hex(0xfaf7ff), sub: .hex(0xd5c8f5),
            row: .hex(0x704cc8, 0.5), panel: .hex(0x3a2176, 0.82), button: .hex(0xf3edff), buttonInk: .hex(0x30186b),
            fill: .hex(0xe6d7ff, 0.24), dot: .hex(0x7a4fd6))
        case .green: Palette(
            background: .hex(0x04241a), glow: .hex(0x13664a), ink: .hex(0xf4fffa), sub: .hex(0xb9e0cf),
            row: .hex(0x227a5a, 0.52), panel: .hex(0x094430, 0.82), button: .hex(0xe9fff6), buttonInk: .hex(0x053626),
            fill: .hex(0xd2ffeb, 0.22), dot: .hex(0x1f8a63))
        }
    }
}

nonisolated struct Palette: Equatable, Sendable {
    var background, glow, ink, sub, row, panel, button, buttonInk, fill, dot: Color
}

extension Color {
    nonisolated static func hex(_ value: UInt32, _ opacity: Double = 1) -> Color {
        Color(.sRGB, red: Double(value >> 16 & 255) / 255, green: Double(value >> 8 & 255) / 255,
              blue: Double(value & 255) / 255, opacity: opacity)
    }
}

extension EnvironmentValues {
    @Entry var palette: Palette = GlassColor.black.palette
}

/// Flat background with one soft glow at the lower right.
struct Backdrop: View {
    @Environment(\.palette) private var palette

    var body: some View {
        GeometryReader { proxy in
            let side = max(proxy.size.width, proxy.size.height * 0.7)
            palette.background
            Circle()
                .fill(RadialGradient(colors: [palette.glow, palette.glow.opacity(0)], center: .center, startRadius: side * 0.2, endRadius: side * 0.62))
                .frame(width: side * 1.24, height: side * 1.24)
                .position(x: proxy.size.width * 0.83, y: proxy.size.height * 0.6)
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
