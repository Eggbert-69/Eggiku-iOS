import EggikuSourceAPI
import SwiftUI

struct GlassCircle: View {
    @Environment(\.palette) private var palette
    var title: LocalizedStringKey
    var symbol: String
    var size: CGFloat = 44
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .labelStyle(.iconOnly)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(palette.ink)
                .frame(width: size, height: size)
                // A little bigger than it looks, so a tap on the edge still counts.
                .contentShape(Circle().inset(by: -5))
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.tint(palette.panel).interactive(), in: .circle)
    }
}

/// The one solid button: Resume.
struct SolidButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(palette.buttonInk)
            .padding(.horizontal, 24)
            .frame(minHeight: 48)
            .background(palette.button, in: .capsule)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.85 : 1)
            .animation(Motion.quick, value: configuration.isPressed)
    }
}

struct ProgressLine: View {
    @Environment(\.palette) private var palette
    var value: Double

    var body: some View {
        Capsule().fill(palette.fill)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(palette.ink).frame(width: proxy.size.width * min(1, max(0, value)))
                }
            }
            .frame(height: 5)
            .animation(Motion.move, value: value)
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue(value.formatted(.percent.precision(.fractionLength(0))))
    }
}

/// Covers already on screen somewhere, so the next screen can show them in its first frame.
enum CoverMemory {
    private static let covers: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 60 << 20
        return cache
    }()

    static func clear() { covers.removeAllObjects() }

    static func cover(_ url: URL?) -> UIImage? { url.flatMap { covers.object(forKey: $0 as NSURL) } }

    /// Keeps the sharpest copy seen.
    static func keep(_ image: UIImage, for url: URL) {
        if let old = cover(url), old.size.width >= image.size.width { return }
        covers.setObject(image, forKey: url as NSURL, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
    }
}

/// Fills reserved space, then fades in unless the cover was already on screen. Never changes layout.
struct CoverArt: View {
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    var url: URL?
    var alignment: Alignment = .center
    @State private var image: UIImage?
    @State private var shownURL: URL?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                palette.fill
                if let image = image ?? CoverMemory.cover(url) {
                    Image(uiImage: image).resizable().scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height, alignment: alignment)
                        .transition(.opacity)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
            .task(id: url) { await load(width: proxy.size.width) }
        }
        .accessibilityHidden(true)
    }

    private func load(width: CGFloat) async {
        guard let url, width > 0, shownURL != url else { return }
        // Round up so folding doesn't fetch a slightly different size.
        let pixels = max(320, Int((width * scale / 320).rounded(.up)) * 320)
        guard let loaded = try? await ImageLoader.shared.image(URLRequest(url: url), width: pixels), !Task.isCancelled else { return }
        if CoverMemory.cover(url) == nil { withAnimation(Motion.soft) { image = loaded } } else { image = loaded }
        CoverMemory.keep(loaded, for: url)
        shownURL = url
    }
}

struct SectionTitle<Trailing: View>: View {
    @Environment(\.palette) private var palette
    var title: LocalizedStringKey
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(.headline, weight: .bold)).foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            trailing.font(.footnote).foregroundStyle(palette.sub)
        }
        .padding(.horizontal, 6)
        .frame(minHeight: 30)
    }
}

extension SectionTitle where Trailing == EmptyView {
    init(title: LocalizedStringKey) { self.init(title: title) { EmptyView() } }
}

/// A plain tinted group. Lists aren't glass; glass is kept for controls.
struct Group26<Content: View>: View {
    @Environment(\.palette) private var palette
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .background(palette.row, in: .rect(cornerRadius: 26))
            .clipShape(.rect(cornerRadius: 26))
    }
}

struct RowLine: View {
    @Environment(\.palette) private var palette
    var body: some View { palette.fill.frame(height: 1) }
}

struct SettingRow<Value: View>: View {
    @Environment(\.palette) private var palette
    var title: LocalizedStringKey
    var height: CGFloat = 54
    @ViewBuilder var value: Value

    var body: some View {
        HStack(spacing: 16) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(palette.ink)
            Spacer(minLength: 0)
            value.font(.subheadline).foregroundStyle(palette.sub)
        }
        .padding(.horizontal, 18)
        .frame(minHeight: height)
    }
}

struct PageTitle: View {
    @Environment(\.palette) private var palette
    @Environment(\.pose) private var pose
    var title: LocalizedStringKey
    var symbol: String
    var buttonTitle: LocalizedStringKey
    /// Set when the button's screen grows out of the button.
    var zoomID: String?
    var action: () -> Void

    var body: some View {
        HStack {
            Text(title).font(.system(size: pose.kind == .folded ? 30 : 36, weight: .bold)).foregroundStyle(palette.ink)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let zoomID {
                GlassCircle(title: buttonTitle, symbol: symbol, action: action).zoomSource(zoomID, cornerRadius: 22)
            } else {
                GlassCircle(title: buttonTitle, symbol: symbol, action: action)
            }
        }
        .frame(minHeight: 44)
    }
}

struct CoverTile: View {
    @Environment(LibraryStore.self) private var library
    @Environment(DownloadStore.self) private var downloads
    @Environment(\.palette) private var palette
    @Environment(\.actions) private var actions
    @Environment(\.pose) private var pose
    var entry: LibraryEntry
    var place: String

    var body: some View {
        let zoomID = "\(place)-\(entry.series.key.fileName)"
        Button { actions.open(entry.series, zoomID) } label: {
            VStack(alignment: .leading, spacing: 0) {
                CoverArt(url: entry.series.coverURL)
                    .aspectRatio(pose.kind == .folded ? 0.83 : 0.76, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        GeometryReader { proxy in
                            Rectangle().fill(.black.opacity(0.55))
                            Rectangle().fill(.white).frame(width: proxy.size.width * entry.progress)
                        }
                        .frame(height: 4)
                    }
                    .clipShape(.rect(cornerRadius: 13))
                    .zoomSource(zoomID, cornerRadius: 13)
                Text(entry.series.title).font(.footnote.weight(.semibold)).lineLimit(1).padding(.top, 7)
                    .foregroundStyle(palette.ink)
                Text(entry.status).font(.caption).foregroundStyle(palette.sub)
            }
        }
        .buttonStyle(.tapOnly)
        .contextMenu { SeriesMenu(series: entry.series, library: library, downloads: downloads) { actions.read(entry.series, $0, zoomID) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(entry.series.title), \(entry.status)")
        .accessibilityAddTraits(.isButton)
    }
}
