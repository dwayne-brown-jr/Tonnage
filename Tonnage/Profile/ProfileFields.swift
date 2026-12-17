import SwiftUI
import TonnageCore

/// The editable athlete-profile fields, bound directly to `@AppStorage` so edits
/// persist immediately. Reused by first-run setup and Settings. Everything past the
/// name is optional — the more that's filled in, the better the coach tailors.
struct ProfileFields: View {
    @AppStorage(ProfileStore.Key.name) private var name = ""
    @AppStorage(ProfileStore.Key.age) private var age = 0
    @AppStorage(ProfileStore.Key.sex) private var sexRaw = BiologicalSex.unspecified.rawValue
    @AppStorage(ProfileStore.Key.height) private var heightInches = 0
    @AppStorage(ProfileStore.Key.weight) private var weightLb = 0
    @AppStorage(ProfileStore.Key.goal) private var goalRaw = TrainingGoal.recomp.rawValue
    // Nothing picked until they answer; an unanswered level isn't sent as "returning".
    @AppStorage(ProfileStore.Key.experience) private var experienceRaw = ""
    @AppStorage(ProfileStore.Key.limitations) private var limitations = ""

    private var sex: BiologicalSex { BiologicalSex(rawValue: sexRaw) ?? .unspecified }
    private var goal: TrainingGoal { TrainingGoal(rawValue: goalRaw) ?? .recomp }
    private var experience: ExperienceLevel? { ExperienceLevel(rawValue: experienceRaw) }

    // The text fields type into local drafts and save through on every change. Bound straight
    // to saved settings, each keystroke re-rendered the screen under the field and fast typing
    // lost letters ("Sam" saved as "Sm").
    @State private var nameDraft = ""
    @State private var limitationsDraft = ""
    @State private var draftsLoaded = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            field("Your name") {
                TextField("First name", text: $nameDraft)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .modifier(InputStyle())
                    .onChange(of: nameDraft) { _, new in if name != new { name = new } }
            }

            HStack(alignment: .top, spacing: DS.Spacing.md) {
                field("Age") {
                    TextField("32", text: digits($age))
                        .keyboardType(.numberPad)
                        .modifier(InputStyle())
                }
                field("Weight (lb)") {
                    TextField("180", text: digits($weightLb))
                        .keyboardType(.numberPad)
                        .modifier(InputStyle())
                }
            }

            field("Height") {
                HStack(spacing: DS.Spacing.md) {
                    TextField("5", text: feetText)
                        .keyboardType(.numberPad)
                        .modifier(InputStyle())
                    Text("ft").font(DSFont.caption).foregroundStyle(Color.textTertiary)
                    TextField("11", text: inchesText)
                        .keyboardType(.numberPad)
                        .modifier(InputStyle())
                    Text("in").font(DSFont.caption).foregroundStyle(Color.textTertiary)
                }
            }

            field("Sex") {
                chips(BiologicalSex.allCases, selected: sex, label: \.label) { sexRaw = $0.rawValue }
            }

            field("Goal") {
                chips(TrainingGoal.allCases, selected: goal, label: \.label) { goalRaw = $0.rawValue }
            }

            field("Experience") {
                chips(ExperienceLevel.allCases, selected: experience, label: \.label) { experienceRaw = $0.rawValue }
            }

            CoachingIntakeFields()

            field("Anything to train around?") {
                TextField("Injuries, limitations, things to avoid…", text: $limitationsDraft, axis: .vertical)
                    .lineLimit(2...4)
                    .modifier(InputStyle())
                    .onChange(of: limitationsDraft) { _, new in if limitations != new { limitations = new } }
            }
        }
        .onAppear {
            guard !draftsLoaded else { return }
            nameDraft = name; limitationsDraft = limitations; draftsLoaded = true
        }
    }

    // MARK: Pieces

    private func field(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.sm) {
            Text(title).dsLabel()
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chips<T: Identifiable & Hashable>(
        _ options: [T], selected: T?, label: KeyPath<T, String>, pick: @escaping (T) -> Void
    ) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: DS.Spacing.sm)], spacing: DS.Spacing.sm) {
            ForEach(options) { option in
                let isSelected = option == selected
                Button {
                    pick(option)
                    Haptics.selection()
                } label: {
                    Text(option[keyPath: label])
                        .font(.system(.subheadline, weight: .semibold))
                        .lineLimit(1).minimumScaleFactor(0.8)   // "Prefer not to say" touched the edges
                        .padding(.horizontal, 6)
                        .foregroundStyle(isSelected ? Color.onAccent : Color.textPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DS.Spacing.sm + 2)
                        .background(
                            RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous)
                                .fill(isSelected ? Color.accent : Color.surfaceElevated2)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Numeric bindings (Int 0 == unset → blank field with placeholder)

    private func digits(_ value: Binding<Int>) -> Binding<String> {
        Binding(
            get: { value.wrappedValue > 0 ? String(value.wrappedValue) : "" },
            set: { value.wrappedValue = Int($0.filter(\.isNumber)) ?? 0 }
        )
    }

    private var feetText: Binding<String> {
        Binding(
            get: { heightInches > 0 ? String(heightInches / 12) : "" },
            set: { heightInches = (Int($0.filter(\.isNumber)) ?? 0) * 12 + (heightInches % 12) }
        )
    }

    private var inchesText: Binding<String> {
        Binding(
            get: { heightInches > 0 ? String(heightInches % 12) : "" },
            set: { heightInches = (heightInches / 12) * 12 + min(11, Int($0.filter(\.isNumber)) ?? 0) }
        )
    }
}

/// Shared text-field chrome for the profile inputs.
private struct InputStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(DSFont.body)
            .foregroundStyle(Color.textPrimary)
            .padding(DS.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surfaceElevated2, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
    }
}
