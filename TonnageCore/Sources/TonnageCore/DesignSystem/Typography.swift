import SwiftUI

/// Type scale. Built on text-style system fonts so everything scales with Dynamic
/// Type for free. Headers are plain system sans at medium/semibold weight in
/// sentence case (quiet, modern); all numbers + metadata use a MONOSPACED design.
///
/// `sized(_:)` is the escape hatch for one-off sizes (rings, hero numerals): it
/// keeps the size but still scales with Dynamic Type, unlike `.system(size:)`.
public enum DSFont {

    // Display / headers — regular width, restrained weight.
    public static var displayXL: Font { .system(.largeTitle, design: .default, weight: .semibold) }
    public static var display:   Font { .system(.title,      design: .default, weight: .semibold) }
    /// Tab screen titles (Tonnage, Coach, Move, Data, Settings): compact, so the
    /// content under it gets the attention.
    public static var screenTitle: Font { .system(.title3,   design: .default, weight: .semibold) }
    public static var title:     Font { .system(.title2,     design: .default, weight: .medium) }
    public static var headline:  Font { .system(.headline,   weight: .medium) }

    // Body text.
    public static var body:      Font { .system(.body) }
    public static var callout:   Font { .system(.callout) }
    public static var caption:   Font { .system(.caption) }

    // Numbers + metadata — monospaced.
    public static var numberXL:  Font { .system(.largeTitle,  design: .monospaced, weight: .medium) }
    public static var number:    Font { .system(.title3,      design: .monospaced, weight: .medium) }
    public static var numberSm:  Font { .system(.subheadline, design: .monospaced, weight: .regular) }
    public static var mono:      Font { .system(.caption,     design: .monospaced, weight: .regular) }
}

// MARK: - Label styling

/// Small secondary-colored section label, in the casing it was written in
/// (sentence case). Use `.dsLabel()` so label size/colour stay consistent app-wide.
public struct DSLabelModifier: ViewModifier {
    public func body(content: Content) -> some View {
        content
            .font(DSFont.caption)
            .foregroundStyle(Color.textSecondary)
    }
}

public extension View {
    func dsLabel() -> some View { modifier(DSLabelModifier()) }
}
