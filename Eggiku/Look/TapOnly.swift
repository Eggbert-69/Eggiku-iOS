import SwiftUI

/// For rows and covers you might swipe across. A normal button still counts a sideways swipe as a tap
/// if your finger lifts inside it, so swiping back could open a chapter. This one needs a real tap.
struct TapOnlyButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .onTapGesture { configuration.trigger() }
            .accessibilityAction { configuration.trigger() }
    }
}

extension PrimitiveButtonStyle where Self == TapOnlyButtonStyle {
    static var tapOnly: TapOnlyButtonStyle { TapOnlyButtonStyle() }
}
