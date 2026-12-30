import SwiftUI
import UIKit

/// Asks the screen for its full 120 frames a second while something is being scrolled. Left alone, iOS often settles for fewer.
/// Low Power Mode and the "Limit Frame Rate" accessibility setting still win.
final class SmoothScrolling: NSObject {
    static let shared = SmoothScrolling()
    private var link: CADisplayLink?
    private var holders: Set<ObjectIdentifier> = []
    var isOn: Bool { link != nil }

    func hold(_ owner: AnyObject, _ on: Bool) {
        if on { holders.insert(ObjectIdentifier(owner)) } else { holders.remove(ObjectIdentifier(owner)) }
        if holders.isEmpty {
            link?.invalidate()
            link = nil
        } else if link == nil {
            // Made again for each scroll, so it belongs to whichever display is in use.
            let screen = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.screen }.first
            let link = screen?.displayLink(withTarget: self, selector: #selector(tick)) ?? CADisplayLink(target: self, selector: #selector(tick))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            self.link = link
        }
    }

    @objc private func tick() {}
}

extension View {
    func scrollsSmoothly() -> some View { modifier(ScrollsSmoothly()) }
}

private struct ScrollsSmoothly: ViewModifier {
    private final class Owner {}
    @State private var owner = Owner()

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in SmoothScrolling.shared.hold(owner, phase != .idle) }
            .onDisappear { SmoothScrolling.shared.hold(owner, false) }
    }
}
