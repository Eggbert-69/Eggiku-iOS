import SwiftUI

/// Every animation in the app uses one of these. All are interruptible springs.
enum Motion {
    /// Buttons, controls appearing, highlights.
    static let quick = Animation.spring(duration: 0.28, bounce: 0.08)
    /// Things that move across the screen.
    static let move = Animation.spring(duration: 0.42, bounce: 0.12)
    /// Glass color changes and image fades.
    static let soft = Animation.spring(duration: 0.5, bounce: 0)

    static func adapted(_ animation: Animation, reduce: Bool) -> Animation {
        reduce ? .easeOut(duration: 0.18) : animation
    }
}
