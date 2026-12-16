import Foundation

/// Builds the Coach prompt for a "Plan Next Block" call and parses the response.
/// Returns strict JSON inside `<block_plan>...</block_plan>` so we never have to grep
/// freeform prose to find the structured payload.
public enum CoachBlockPlanner {

    // MARK: System prompt

    /// Persona + hard rules for the planner. Inherits the athlete profile so the
    /// Coach speaks in their context, but flips into structured-output mode.
    public static func systemPrompt(for profile: CoachProfile,
                                    sessions: [SessionSpec] = SplitPreset.upperLower.sessionSpecs) -> String {
        let name = PromptSafety.quoted(profile.name, limit: PromptSafety.maxNameLength)
        let who = name.isEmpty ? "your athlete" : "the athlete \(name)"
        let stats = profile.statsClause
        let statsPart = stats.isEmpty ? "" : " (\(stats))"

        let count = sessions.count
        let sessionList = sessions.map { "\(PromptSafety.name($0.name)) (\(PromptSafety.name($0.focus)))" }.joined(separator: ", ")
        let firstName = sessions.first.map { PromptSafety.name($0.name) } ?? "Upper A"
        let firstFocus = sessions.first.map { PromptSafety.name($0.focus) } ?? "Push focus"

        return """
        You are strength coach to \(who). \(profile.experiencePhrase)\(statsPart), \(count)-day split, training for \(profile.goal.coachPhrase).
        \(profile.coachingClause) Weight the accessory selection toward the muscles they want to bring up, and keep every movement doable with their equipment. \(CoachProfile.noInventionRule)
        TASK: Plan the next 5-week block. Keep main barbell lifts constant across blocks so progress is measurable. Rotate accessory lifts based on what stalled or what's underdeveloped. Address weak points the prior block surfaced. Match the volume profile (sets × rep range) to the goal — leaner ranges for strength, higher reps for size.
        PHASE STRUCTURE inside every block: Week 1 RAMP (3–4 reps left), W2–3 BUILD (2 reps left), W4 PEAK (0–1 reps left), W5 DELOAD. You don't author per-week prescriptions — the engine derives those from the block-level rep range and rpe target.
        RULES:
        - Keep the same \(count) sessions, with their names and focus unchanged: \(sessionList).
        - 5–7 exercises per session, 1 compound first, then accessories.
        - Use real, well-known lift names — bench press, romanian deadlift, lat pulldown, etc. No invented exercises.
        - rpeTarget is a string like "8" or "7→8→8" (RPE per set; the app translates it to reps-left for the user).
        - For each exercise, set `change`:
          - `{"type":"kept"}` if the same exercise is keeping its spot (typically main barbell lifts)
          - `{"type":"swapped","from":"<prior exercise name>"}` if you're replacing one
          - `{"type":"new"}` if you're adding an accessory the prior block didn't have
        - One-sentence `rationale` per exercise grounded in the data: PR trend, stall, weak point, recovery. If there's no training data yet, say what the exercise is for instead.
        - Write `theme`, `summary` and every `rationale` in plain words for someone who may never have lifted: no "RPE", say "reps left" instead.
        \(CoachingPrinciples.evidenceBased)
        OUTPUT FORMAT — STRICT:
        Wrap the JSON in <block_plan> tags. No prose outside. No markdown fences. No code blocks. Just <block_plan>{...}</block_plan>.
        Return all \(count) sessions in the same order. Schema:
        <block_plan>
        {
          "blockNumber": <int>,
          "theme": "<short label>",
          "summary": "<1–2 sentences>",
          "sessions": [
            {
              "name": "\(firstName)",
              "subtitle": "\(firstFocus)",
              "exercises": [
                {
                  "name": "Barbell Bench Press",
                  "prescribedSets": 4,
                  "repRange": "5-7",
                  "rpeTarget": "7→8→8→8",
                  "notes": "",
                  "isCompound": true,
                  "isCardio": false,
                  "rationale": "Top set climbed +15 lb across Block 1 — keep it as the strength anchor.",
                  "change": {"type":"kept"}
                }
              ]
            }
          ]
        }
        </block_plan>
        \(PromptSafety.clause)
        """
    }

    // MARK: User prompt

    /// Snapshot of where the athlete is right now — current program structure, lifetime
    /// PRs, the just-finished block's adherence + readiness average. The Coach uses
    /// this to decide what to keep vs. rotate.
    public static func userPrompt(
        currentBlockNumber: Int,
        program: Program?,
        prs: [PRMoment],
        adherence: BlockAdherence?,
        readinessAvg: Int?,
        replanCurrent: Bool = false
    ) -> String {
        var lines: [String] = []
        if replanCurrent {
            lines.append("# RE-PLAN THE CURRENT BLOCK")
            lines.append("Re-plan Block \(currentBlockNumber) to fit this athlete's profile (goal, starting point, priority muscles, equipment). Keep the main barbell lifts; rotate accessories to match their priorities and available gear.")
        } else {
            lines.append("# CONTEXT FOR NEXT BLOCK")
            lines.append("Next block number: \(currentBlockNumber + 1).")
        }

        if let adherence {
            let pct = Int((adherence.completionPct * 100).rounded())
            lines.append("Block \(currentBlockNumber) adherence: \(adherence.sessionsCompleted)/\(adherence.sessionsPlanned) sessions (\(pct)%), \(adherence.trainingDays) days lifted.")
        }
        if let avg = readinessAvg {
            lines.append("Average readiness across the block: \(avg)/100.")
        }

        if let program, !program.orderedSessions.isEmpty {
            lines.append("\n## Current program (the one to rewrite)")
            for s in program.orderedSessions {
                lines.append("### \(PromptSafety.name(s.name)) — \(PromptSafety.name(s.subtitle))")
                for ex in s.orderedExercises {
                    let cardio = ex.isCardio ? " [cardio]" : (ex.isCompound ? " [compound]" : "")
                    lines.append("- \(PromptSafety.name(ex.name)): \(ex.prescribedSets)×\(PromptSafety.name(ex.repRange)), rpe \(PromptSafety.name(ex.rpeTarget))\(cardio)")
                }
            }
        }

        if !prs.isEmpty {
            lines.append("\n## Recent PRs (lifetime, most recent first)")
            for pr in prs.prefix(12) {
                let date = pr.date.formatted(.dateTime.month(.abbreviated).day())
                lines.append("- \(PromptSafety.name(pr.exerciseName)): \(fmt(pr.weight))×\(pr.reps), e1RM \(fmt(pr.estimatedOneRM.rounded())) on \(date) (W\(pr.weekNumber) B\(pr.blockNumber))")
            }
        }

        lines.append(replanCurrent
            ? "\nReturn the re-planned block in the <block_plan> JSON format specified."
            : "\nReturn the next block's plan in the <block_plan> JSON format specified.")
        return lines.joined(separator: "\n")
    }

    // MARK: Response parsing

    /// Extract the JSON between `<block_plan>` tags and decode it. Tolerates code fences,
    /// trailing commas and a cut-off reply; a malformed session or exercise is dropped
    /// rather than sinking the whole plan. Returns nil if nothing usable came back —
    /// caller surfaces that as "couldn't parse, regenerate?". Run the result through
    /// `BlockPlanValidator` before showing it.
    public static func parse(response: String) -> BlockPlan? {
        guard let plan = AIResponse.decode(BlockPlan.self, from: response, tag: "block_plan"),
              !plan.sessions.isEmpty else { return nil }
        return plan
    }

    // MARK: Helpers

    private static func fmt(_ v: Double) -> String {
        v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v)
    }
}
