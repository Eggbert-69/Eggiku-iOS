import SwiftUI

/// How much room there is right now. Worked out from the space given, never from the model of phone.
struct Pose: Equatable {
    enum Kind { case folded, unfolded, landscape }
    var kind = Kind.folded
    var size = CGSize.zero
    var insets = EdgeInsets()
    /// The band across the middle that text and controls stay out of.
    var crease = CGRect.zero

    var side: CGFloat { kind == .folded ? 18 : 24 }
    /// Where content below the crease starts, measured from the top of the screen.
    var lowerStart: CGFloat { crease.maxY }

    /// Room between a page title and the crease, for screens whose first half has to end above it.
    var roomAboveCrease: CGFloat { crease.minY - 8 - max(20, insets.top) - 52 }

    init() {}

    init(proxy: GeometryProxy, wide: Bool) {
        insets = proxy.safeAreaInsets
        size = CGSize(width: proxy.size.width + insets.leading + insets.trailing,
                      height: proxy.size.height + insets.top + insets.bottom)
        kind = size.width > size.height ? .landscape : wide ? .unfolded : .folded
        let fold = proxy.reservedRegions(kind: .division, options: .includeInactive).first?.frame
            .offsetBy(dx: insets.leading, dy: insets.top)
        let middle = kind == .landscape
            ? CGRect(x: size.width / 2, y: 0, width: 0, height: size.height)
            : CGRect(x: 0, y: size.height / 2, width: size.width, height: 0)
        crease = fold ?? middle
    }
}

extension EnvironmentValues {
    @Entry var pose = Pose()
}

struct PoseReader<Content: View>: View {
    @Environment(\.horizontalSizeClass) private var width
    @ViewBuilder var content: Content

    var body: some View {
        GeometryReader { proxy in
            content
                .environment(\.pose, Pose(proxy: proxy, wide: width == .regular))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
