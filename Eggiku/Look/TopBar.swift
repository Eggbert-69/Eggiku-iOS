import SwiftUI

extension View {
    /// Keeps a title above a scrolling list, and gives it a solid back once anything slides under it.
    func topBar<Bar: View>(spacing: CGFloat = 0, @ViewBuilder _ bar: () -> Bar) -> some View {
        modifier(TopBar(spacing: spacing, bar: bar()))
    }
}

private struct TopBar<Bar: View>: ViewModifier {
    var spacing: CGFloat
    var bar: Bar
    @State private var isOver = false

    func body(content: Content) -> some View {
        content
            .scrollsSmoothly()
            // Before the bar is added, so a row that scrolls sideways inside it isn't the one being watched.
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 3 } action: { _, over in
                withAnimation(Motion.quick) { isOver = over }
            }
            .safeAreaInset(edge: .top, spacing: spacing) {
                bar.background { BarBack().opacity(isOver ? 1 : 0).ignoresSafeArea(edges: .top) }
            }
    }
}

/// Solid enough to read text on, whatever is behind it.
struct BarBack: View {
    @Environment(\.palette) private var palette
    var body: some View {
        palette.background.opacity(0.96).overlay(alignment: .bottom) { palette.fill.frame(height: 1) }
    }
}
