import SwiftUI
import TonnageCore

/// "Tell your coach about you" — captures the athlete profile that personalizes the
/// AI coach. Shown once after first-run onboarding, and re-editable from Settings.
struct ProfileSetupView: View {
    var onFinish: () -> Void
    var finishTitle: String = "Start training"

    @AppStorage(ProfileStore.Key.name) private var name = ""
    @State private var showNameError = false

    private var canFinish: Bool { !name.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        ZStack {
            Color.surface.ignoresSafeArea()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                        ZStack {
                            RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                .fill(Color.accent.opacity(0.14))
                            Image(systemName: "person.fill")
                                .font(.system(.title, weight: .bold))
                                .foregroundStyle(Color.accent)
                        }
                        .frame(width: 64, height: 64)

                        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                            Text("Your coach").dsLabel()
                            Text("Tell your coach\nabout you")
                                .font(DSFont.displayXL)
                                .foregroundStyle(Color.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Just enough to tailor your coaching. It's saved on your phone, and shared with the AI only when you ask Coach something.")
                                .font(DSFont.callout)
                                .foregroundStyle(Color.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        ProfileFields()
                    }
                    .padding(.horizontal, DS.Spacing.xl)
                    .padding(.top, DS.Spacing.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)

                VStack(spacing: DS.Spacing.xs) {
                    if showNameError && !canFinish {
                        Label("Enter your name to continue.", systemImage: "exclamationmark.circle.fill")
                            .font(DSFont.caption).foregroundStyle(Color.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button {
                        // Close the keyboard first: that commits the word still being typed,
                        // which otherwise was lost (typing "Sam" and tapping saved "Sa").
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder),
                                                        to: nil, from: nil, for: nil)
                        DispatchQueue.main.async {
                            // Don't fail silently: if the one required field is blank, say so.
                            guard canFinish else {
                                withAnimation(DS.spring) { showNameError = true }
                                Haptics.warning()
                                return
                            }
                            name = name.trimmingCharacters(in: .whitespaces)
                            Haptics.success()
                            onFinish()
                        }
                    } label: {
                        Text(finishTitle)
                            .font(.system(.headline, weight: .bold))
                            .foregroundStyle(canFinish ? Color.onAccent : Color.textSecondary)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, DS.Spacing.md)
                            .background(canFinish ? Color.accent : Color.surfaceElevated2,
                                        in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, DS.Spacing.lg)
                .padding(.bottom, DS.Spacing.lg)
                .padding(.top, DS.Spacing.sm)
                .onChange(of: name) { _, _ in if canFinish { showNameError = false } }
            }
        }
    }
}

#Preview("Profile setup") {
    ProfileSetupView(onFinish: {})
        .preferredColorScheme(.dark)
}
