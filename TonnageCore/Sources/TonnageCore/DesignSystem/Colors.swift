import SwiftUI

/// Semantic, dark-only palette: a near-black page, soft charcoal cards with thin
/// borders, and one electric "volt" lime accent for the primary action and the
/// number that matters. Coral (`danger`) doubles as the heart-rate colour. Raw hex lives ONLY in this file — views
/// reference names (`.surface`, `.accent`, …), never literals.
public extension Color {

    /// Base app background (#0A0A0A).
    static let surface          = Color(hex: 0x0A0A0A)
    /// One step up — cards, rows. Always paired with a `hairline` border.
    static let surfaceElevated  = Color(hex: 0x171717)
    /// Two steps up — controls, nested panels, pressed states.
    static let surfaceElevated2 = Color(hex: 0x242424)

    /// 15.9:1 on `surface`, 12.2:1 on `surfaceElevated2`.
    static let textPrimary      = Color(hex: 0xF5F5F5)
    /// 9.0:1 on `surface`, 6.9:1 on `surfaceElevated2` — AA for normal text everywhere.
    static let textSecondary    = Color(hex: 0xB4B4B4)
    /// 5.3:1 on `surface`, 4.9:1 on `surfaceElevated`.
    /// NOT AA-normal on `surfaceElevated2` (4.1:1) — use `textSecondary` for small
    /// text sitting on the top surface.
    static let textTertiary     = Color(hex: 0x898989)

    /// Volt lime (#D4FF3A). ~17:1 on `surface`.
    /// Used sparingly: primary actions, selection, the one number that matters.
    static let accent           = Color(hex: 0xD4FF3A)
    /// Foreground placed ON an accent fill: near-black.
    /// NEVER white — white on volt is ~1.2:1 and unreadable.
    static let onAccent         = Color(hex: 0x0B0D05)

    /// Borders / dividers. Resolves to ~#2A2A2A on `surface` and ~#333 on cards.
    static let hairline         = Color.white.opacity(0.10)

    /// "Good" status. Deliberately the SAME colour as `accent` (the brand colour is
    /// the success colour) — so never use success vs accent to tell
    /// two states apart; use `warning`, `danger` or `info` for the other state.
    static let success          = Color(hex: 0xD4FF3A)
    /// Caution / "watch this" status — orange, clearly apart from the lime accent.
    static let warning          = Color(hex: 0xFF9F0A)
    /// 5.5:1 on `surface`, 4.2:1 on `surfaceElevated2` (large text / icons only).
    static let danger           = Color(hex: 0xFF5A4F)
    /// Second data colour for charts that need a series next to the accent. 6.9:1 on `surface`.
    static let info             = Color(hex: 0x6E9BF5)
}

extension Color {
    /// 0xRRGGBB convenience. Internal — keeps hex confined to the palette definition.
    init(hex: UInt32, opacity: Double = 1) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue:  Double(hex & 0xFF) / 255,
            opacity: opacity
        )
    }
}
