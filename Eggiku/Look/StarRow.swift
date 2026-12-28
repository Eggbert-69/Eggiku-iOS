import SwiftUI

/// Your own rating. Tap a star to set it, and the same star again to take it away.
struct StarRow: View {
    @Environment(\.palette) private var palette
    var rating: Int
    var set: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(1...5, id: \.self) { star in
                Button { set(star == rating ? 0 : star) } label: {
                    Image(systemName: "star.fill").font(.system(size: 15)).foregroundStyle(palette.ink).opacity(star <= rating ? 1 : 0.3)
                        .frame(width: 20, height: 17)
                        // Taller than it looks, so it's easy to tap.
                        .padding(.vertical, 12).padding(.horizontal, 5).contentShape(.rect).padding(.vertical, -12).padding(.trailing, -5)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, -5)
        .sensoryFeedback(.selection, trigger: rating)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Your rating")
        .accessibilityValue(rating == 0 ? "Not rated" : rating == 1 ? "1 star" : "\(rating) stars")
        .accessibilityAdjustableAction { set(min(5, max(0, rating + ($0 == .increment ? 1 : -1)))) }
    }
}
