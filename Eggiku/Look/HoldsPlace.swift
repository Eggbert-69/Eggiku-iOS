import SwiftUI

/// Remembers how far a list has scrolled, without redrawing anything as it moves.
final class ScrollTrack {
    /// Counted from the top of the content, so 0 is the very top whatever bar sits above it.
    var offset: CGFloat = 0
    private var moving: Task<Void, Never>?

    /// Goes to an offset, then checks it really landed there and corrects it if a bar shifted it.
    func move(_ position: Binding<ScrollPosition>, to wanted: CGFloat) {
        moving?.cancel()
        moving = Task {
            var asked = wanted
            for _ in 0..<5 {
                position.wrappedValue.scrollTo(y: asked)
                try? await Task.sleep(for: .milliseconds(40))
                guard !Task.isCancelled else { return }
                let miss = wanted - offset
                if abs(miss) < 1 { return }
                // Far off means it hasn't been laid out yet, so it's simply asked again.
                asked = abs(miss) <= 200 ? asked + miss : wanted
            }
        }
    }
}

extension View {
    func tracksScroll(_ track: ScrollTrack, _ position: Binding<ScrollPosition>) -> some View {
        scrollPosition(position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { _, offset in track.offset = offset }
    }

    /// Keeps the same rows on screen when folding changes how much sits above them.
    func holdsPlace(above: CGFloat) -> some View { modifier(HoldsPlace(above: above)) }
}

private struct HoldsPlace: ViewModifier {
    @Environment(\.pose) private var pose
    /// The height of everything before the first row.
    var above: CGFloat
    private final class Turn { var last: (offset: CGFloat, above: CGFloat, at: Date)? }
    @State private var track = ScrollTrack()
    @State private var turn = Turn()
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content
            .tracksScroll(track, $position)
            .scrollsSmoothly()
            .onChange(of: pose.kind) { turn.last = (track.offset, above, .now) }
            .onChange(of: above) { _, new in
                // Only a fold moves you. The space above can change for other reasons, like a longer title.
                guard let turn = turn.last, turn.at.timeIntervalSinceNow > -1.5, turn.offset > 0 else { return }
                let past = turn.offset - turn.above
                track.move($position, to: past > 0 ? past + new : min(turn.offset, new))
            }
    }
}
