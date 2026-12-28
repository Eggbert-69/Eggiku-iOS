import SwiftUI

extension View {
    /// Keeps the same rows on screen when folding changes how much sits above them.
    func holdsPlace(above: CGFloat) -> some View { modifier(HoldsPlace(above: above)) }
}

private struct HoldsPlace: ViewModifier {
    @Environment(\.pose) private var pose
    /// The height of everything before the first row.
    var above: CGFloat
    private final class Track {
        var offset: CGFloat = 0
        var turn: (offset: CGFloat, above: CGFloat, at: Date)?
    }
    @State private var track = Track()
    @State private var position = ScrollPosition()

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top } action: { [track] _, offset in track.offset = offset }
            .onChange(of: pose.kind) { track.turn = (track.offset, above, .now) }
            .onChange(of: above) { old, new in
                // Only a fold moves you. The space above can change for other reasons, like a longer title.
                guard let turn = track.turn, turn.at.timeIntervalSinceNow > -1.5, turn.offset > 0 else { return }
                let past = turn.offset - turn.above
                position.scrollTo(y: past > 0 ? past + new : min(turn.offset, new))
            }
    }
}
