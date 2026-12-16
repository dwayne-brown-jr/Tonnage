import SwiftUI

/// Flat surface card: one step up from the page, hairline border, small corner, no shadow. The base container for grouped content across the app.
public struct Card<Content: View>: View {
    private let padding: CGFloat
    private let content: Content

    public init(padding: CGFloat = DS.Spacing.lg, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.surfaceElevated,
                in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous)
                    .strokeBorder(Color.hairline, lineWidth: DS.Stroke.hairline)
            )
    }
}

#Preview("Card") {
    ZStack {
        Color.surface.ignoresSafeArea()
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                Text("Tonnage").dsLabel()
                Text("Total Volume").font(DSFont.title).foregroundStyle(Color.textPrimary)
                Text("18,420 lb").font(DSFont.numberXL).foregroundStyle(Color.accent)
            }
        }
        .padding(DS.Spacing.lg)
    }
    .preferredColorScheme(.dark)
}
