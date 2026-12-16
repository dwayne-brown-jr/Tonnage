import SwiftUI

/// Core layout + motion tokens.
///
/// Tonnage's tone is a modern dark fitness app: soft rounded cards on near-black,
/// pill-shaped primary actions, even spacing. Every view pulls from here — no inline magic numbers.
public enum DS {

    /// 4pt base spacing scale.
    public enum Spacing {
        public static let xs: CGFloat = 4
        public static let sm: CGFloat = 8
        public static let md: CGFloat = 16
        public static let lg: CGFloat = 24
        public static let xl: CGFloat = 32
        public static let xxl: CGFloat = 48
        /// Gap between a tab's content (title, cards) and the screen edge — the same on
        /// every tab, so titles and cards don't shift when switching tabs.
        public static let screen: CGFloat = 16
    }

    /// Corner-radius family. Soft, generous corners: 10 for controls, 18 for cards, 24 for hero panels.
    public enum Radius {
        public static let none: CGFloat = 0
        public static let sm: CGFloat = 10
        public static let md: CGFloat = 18
        public static let lg: CGFloat = 24
        public static let full: CGFloat = 999
    }

    public enum Stroke {
        public static let hairline: CGFloat = 1
    }

    // MARK: Motion

    /// Default spring for most state changes (set completion, expand/collapse).
    public static let spring = Animation.spring(response: 0.40, dampingFraction: 0.82)
    /// Snappier spring for small, frequent interactions (steppers, toggles).
    public static let snappySpring = Animation.spring(response: 0.26, dampingFraction: 0.78)
}
