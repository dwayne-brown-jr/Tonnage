import SwiftUI
import UIKit
import TonnageCore

/// The picture behind a session or exercise. Looks in the asset catalog for a photo and
/// falls back to the accent wash + glyph when there isn't one, so photos can be added one
/// at a time without touching any screen. Every photo gets the same black-and-white
/// treatment here, so mixed sources still look like one set.
///
/// Lookup order (asset names, lowercase, words joined by "-"):
///   1. `exercise-<name>`      e.g. exercise-barbell-bench-press
///   2. `move-<movement>`      the shared photo for that kind of exercise (see `movementAsset`)
///   3. `session-<name>`       e.g. session-upper-a
///   4. `session-<focus word>` e.g. session-push, session-squat, session-pull, session-hinge
///   5. `session-default`
struct SessionArtwork: View {
    var exerciseName: String? = nil
    var sessionName: String = ""
    var focus: String = ""
    /// How much of the photo shows through the darkening scrim (the text sits on top).
    var dim: Double = 0.55
    /// How dark the bottom edge gets. Cards fade almost to the page colour so text below
    /// them sits on a solid ground; the full-screen player keeps the photo visible.
    var bottomShade: Double = 0.92
    var glyphSize: CGFloat = 190

    static func slug(_ text: String) -> String {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: "-")
    }

    /// The shared photo for an exercise's kind of movement, so every exercise has a picture
    /// without needing one each: all rows share `move-row`, all curls `move-curl`, and so on.
    /// The big barbell lifts reuse the session photos. Order matters: specific words first.
    static func movementAsset(for exerciseName: String) -> String? {
        let n = exerciseName.lowercased()
        func has(_ words: String...) -> Bool { words.contains { n.contains($0) } }
        if has("crunch", "plank", "wood chop", "pallof") { return "move-core" }
        if has("lunge", "split squat", "step-up") { return "move-lunge" }
        if has("stair", "treadmill", "walk", "run", "jog", "ruck") { return "move-cardio" }
        if has("bike", "cycle", "spin", "assault", "echo") { return "move-bike" }
        if has("rowing", "erg") { return "move-rower" }
        if has("push-up", "pushup", "push up") { return "move-pushup" }
        if has("pulldown") && !has("pull-up") { return "move-pulldown" }
        if has("pull-up", "pullup", "chin-up", "hanging") { return "session-pull" }
        if has("lateral raise", "rear-delt", "rear delt") { return "move-shoulders" }
        if has("face pull", "fly", "cable") && !has("row", "curl", "pushdown", "pull-through", "kickback") { return "move-cable" }
        if has("pull-through", "hip thrust", "kickback", "glute") { return "move-glute" }
        if has("row") { return "move-row" }
        if has("dip") { return "move-dips" }
        if has("tricep", "skull", "pushdown") { return "move-triceps" }
        if has("leg press", "leg extension", "leg curl", "hack squat") { return "move-leg-machine" }
        if has("curl") { return "move-curl" }
        if has("calf") { return "move-calf" }
        if has("goblet") { return "move-goblet" }
        if has("squat") { return "session-squat" }
        if has("deadlift", "good morning") { return "session-hinge" }
        if has("shoulder press", "overhead press", "arnold", "military") { return "move-overhead" }
        if has("press") && has("db", "dumbbell", "machine") { return "move-dumbbell-press" }
        if has("bench", "press") { return "session-push" }
        return nil
    }

    static func image(exerciseName: String?, sessionName: String, focus: String) -> UIImage? {
        var names: [String] = []
        if let exerciseName, !exerciseName.isEmpty {
            names.append("exercise-\(slug(exerciseName))")
            if let movement = movementAsset(for: exerciseName) { names.append(movement) }
        }
        if !sessionName.isEmpty { names.append("session-\(slug(sessionName))") }
        names += slug(focus).split(separator: "-").filter { $0 != "focus" }.map { "session-\($0)" }
        names.append("session-default")
        return names.lazy.compactMap { UIImage(named: $0) }.first
    }

    var body: some View {
        // Decoration only. `.clipped()` hides the scaled-to-fill photo's overflow but not
        // its hit area, which reached past the card and swallowed taps on controls above
        // it (the Lift / Active rest / Full rest toggle).
        artwork.allowsHitTesting(false)
    }

    @ViewBuilder private var artwork: some View {
        if let photo = Self.image(exerciseName: exerciseName, sessionName: sessionName, focus: focus) {
            Color.surface
                .overlay {
                    // One treatment for every photo, whatever its source: black and white,
                    // a little more contrast. Colour casts, lighting and
                    // wall colours stop competing, so the set reads as one shoot and the
                    // accent stays the only colour on screen.
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .saturation(0)
                        .contrast(1.18)
                        .brightness(0.02)
                }
                .overlay {
                    // A faint wash of the accent from the top corner ties photos to the palette.
                    RadialGradient(colors: [Color.accent.opacity(0.10), .clear],
                                   center: .topTrailing, startRadius: 0, endRadius: 420)
                        .blendMode(.screen)
                }
                .overlay {
                    LinearGradient(colors: [Color.black.opacity(dim * 0.8), Color.black.opacity(dim), Color.surface.opacity(bottomShade)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .clipped()
                .accessibilityHidden(true)
        } else {
            Color.surfaceElevated
                .overlay {
                    RadialGradient(colors: [Color.accent.opacity(0.20), .clear],
                                   center: .topTrailing, startRadius: 10, endRadius: glyphSize * 2)
                }
                .overlay {
                    Image(systemName: "dumbbell.fill")
                        .font(.system(size: glyphSize, weight: .black))
                        .foregroundStyle(Color.white.opacity(0.045))
                        .rotationEffect(.degrees(-24))
                        .offset(x: glyphSize * 0.45, y: -glyphSize * 0.38)
                }
                .clipped()
                .accessibilityHidden(true)
        }
    }
}
