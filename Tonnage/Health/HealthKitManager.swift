import Foundation
import HealthKit
import SwiftData
import TonnageCore

/// A single dated value for the recovery trend charts.
struct DatedValue: Identifiable, Sendable, Equatable {
    let date: Date
    let value: Double
    var id: Date { date }
}

/// Daily recovery series (HRV / resting HR / sleep) for the Recovery screen.
struct RecoverySeries: Sendable {
    var hrv: [DatedValue] = []
    var restingHR: [DatedValue] = []
    var sleepHours: [DatedValue] = []
    var bodyTempC: [DatedValue] = []
    var respiratoryRate: [DatedValue] = []
}

/// Last night's sleep broken into stages (hours). Deep drives physical recovery, REM
/// supports learning/mood, core (light) is the bulk of the night.
struct SleepStages: Sendable, Equatable {
    var deep: Double = 0
    var rem: Double = 0
    var core: Double = 0
    var total: Double { deep + rem + core }
}

/// Central HealthKit gateway: authorization, reads (bodyweight / resting HR / sleep),
/// and writes (workouts + bodyweight). The app works fully with Health off — every
/// path guards `isAvailable` and tolerates denied access by simply showing no data.
@MainActor
@Observable
final class HealthKitManager {
    struct BodyweightSample: Identifiable, Sendable, Equatable {
        let date: Date
        let pounds: Double
        var id: Date { date }
    }

    private let store = HKHealthStore()

    private(set) var bodyweight: [BodyweightSample] = []     // ascending by date
    private(set) var latestRestingHR: Double?
    private(set) var restingHRBaseline: Double?              // ~14-day mean
    private(set) var latestHRV: Double?                      // SDNN, ms
    private(set) var hrvBaseline: Double?                    // ~14-day mean
    private(set) var lastNightSleepHours: Double?
    private(set) var latestBodyTempC: Double?               // overnight skin/body temp, °C
    private(set) var bodyTempBaselineC: Double?             // ~14-day mean
    private(set) var latestRespiratoryRate: Double?         // breaths/min
    private(set) var respiratoryRateBaseline: Double?       // ~14-day mean
    private(set) var trainedYesterday: Bool = false
    /// When `refresh()` last finished, so the UI can show that it actually ran.
    private(set) var lastRefreshedAt: Date?
    /// Today's readiness straight from Oura when the account is connected and the ring has
    /// synced — preferred over Tonnage's own Health-based score (see `currentReadiness`).
    private(set) var ouraReadiness: Readiness?

    /// Whether the user has been through the auth prompt (HealthKit hides read status).
    var hasRequested: Bool {
        get { UserDefaults.standard.bool(forKey: "hk.requested") }
        set { UserDefaults.standard.set(newValue, forKey: "hk.requested") }
    }

    /// Bumped whenever new read types are added to `readTypes`. Lets us re-prompt users who
    /// authorized an earlier set — HealthKit only surfaces a prompt for the *new* types, so a
    /// re-request is silent for anyone already current.
    private static let authSchemaVersion = 5   // v5: added dietary energy/protein/carbs/fat (Fuel fallback)
    private var authedSchemaVersion: Int {
        get { UserDefaults.standard.integer(forKey: "hk.authVersion") }
        set { UserDefaults.standard.set(newValue, forKey: "hk.authVersion") }
    }

    var isAvailable: Bool { HKHealthStore.isHealthDataAvailable() }

    /// Whether any recovery/body signal actually came back. Read auth is opaque, so this is
    /// how we tell "connected and working" from "connected but nothing here yet" (e.g. no
    /// Apple Watch, or reads were denied) — without ever claiming a false "Connected".
    var hasRecoveryData: Bool {
        latestHRV != nil || latestRestingHR != nil || lastNightSleepHours != nil || !bodyweight.isEmpty
    }

    // Types
    private let bodyMass = HKQuantityType(.bodyMass)
    private let restingHR = HKQuantityType(.restingHeartRate)
    private let heartRate = HKQuantityType(.heartRate)
    private let hrv = HKQuantityType(.heartRateVariabilitySDNN)
    private let activeEnergy = HKQuantityType(.activeEnergyBurned)
    private let sleep = HKCategoryType(.sleepAnalysis)
    private let bodyTemp = HKQuantityType(.bodyTemperature)        // a ring/thermometer that writes temp
    private let wristTemp = HKQuantityType(.appleSleepingWristTemperature)   // Apple Watch S8+ overnight temp
    private let respiratory = HKQuantityType(.respiratoryRate)
    private let distanceWalkRun = HKQuantityType(.distanceWalkingRunning)   // for importing activity distance
    private let distanceCycle = HKQuantityType(.distanceCycling)
    // Nutrition — read-only, and only as a FALLBACK for the coach when Tonnage Fuel hasn't
    // written its own status to the App Group (covers people logging food elsewhere).
    private let dietaryEnergy = HKQuantityType(.dietaryEnergyConsumed)
    private let dietaryProtein = HKQuantityType(.dietaryProtein)
    private let dietaryCarbs = HKQuantityType(.dietaryCarbohydrates)
    private let dietaryFat = HKQuantityType(.dietaryFatTotal)

    private var readTypes: Set<HKObjectType> { [bodyMass, restingHR, heartRate, hrv, activeEnergy, sleep, bodyTemp, wristTemp, respiratory, distanceWalkRun, distanceCycle, dietaryEnergy, dietaryProtein, dietaryCarbs, dietaryFat, HKObjectType.workoutType()] }
    private var shareTypes: Set<HKSampleType> { [HKQuantityType.workoutType(), bodyMass, activeEnergy] }

    // MARK: Authorization

    func requestAuthorization() async {
        guard isAvailable else { return }
        do {
            try await store.requestAuthorization(toShare: shareTypes, read: readTypes)
            hasRequested = true
            authedSchemaVersion = Self.authSchemaVersion
        } catch {
            // The prompt can fail (e.g. a type this device doesn't support) without taking away
            // access already granted — still read whatever we can.
        }
        if hasRequested { await refresh() }
    }

    /// Re-request authorization for connected users when new read types ship (e.g. body
    /// temperature + respiratory rate for ring-based readiness). No-op if never connected or
    /// already current; HealthKit only prompts for the types not yet decided.
    func upgradeAuthorizationIfNeeded() async {
        guard isAvailable, hasRequested, authedSchemaVersion < Self.authSchemaVersion else { return }
        await requestAuthorization()
    }

    func refresh() async {
        guard isAvailable else { return }
        await loadBodyweight()
        await loadResting()
        await loadHRV()
        await loadSleep()
        await loadBodyTemp()
        await loadRespiratory()
        await loadTrainedYesterday()
        ouraReadiness = await OuraService.shared.todayReadiness()
        publishReadinessToFuel()
        lastRefreshedAt = .now
    }

    /// Which recovery signals the last refresh found, e.g. "HRV, resting HR, sleep" — shown
    /// under Refresh so a missing signal (say, sleep not synced from a ring yet) is visible.
    var foundSignals: [String] {
        var s: [String] = []
        if latestHRV != nil { s.append("HRV") }
        if latestRestingHR != nil { s.append("resting HR") }
        if lastNightSleepHours != nil { s.append("sleep") }
        if latestBodyTempC != nil { s.append("temperature") }
        if latestRespiratoryRate != nil { s.append("breathing rate") }
        return s
    }

    /// Mirror today's readiness into the App Group so Tonnage Fuel can adjust targets to
    /// how recovered you are. No-op when there's no score yet.
    func publishReadinessToFuel() {
        FuelBridge.writeReadiness(currentReadiness())
    }

    /// Today's training-readiness read: Oura's own score when it's connected and has one for
    /// today, otherwise Tonnage's read of the latest HealthKit signals.
    func currentReadiness() -> Readiness {
        if let ouraReadiness { return ouraReadiness }
        return ReadinessEngine.evaluate(ReadinessInputs(
            hrvMs: latestHRV, hrvBaselineMs: hrvBaseline,
            restingHR: latestRestingHR, restingHRBaseline: restingHRBaseline,
            sleepHours: lastNightSleepHours, trainedYesterday: trainedYesterday,
            bodyTempC: latestBodyTempC, bodyTempBaselineC: bodyTempBaselineC,
            respiratoryRate: latestRespiratoryRate, respiratoryRateBaseline: respiratoryRateBaseline
        ))
    }

#if DEBUG
    // MARK: Demo data (DEBUG only)
    //
    // The iOS Simulator has no Apple Watch, so it never has HRV / resting HR / sleep —
    // which means the Readiness card and Recovery charts can't be exercised there. This
    // path serves realistic synthetic signals so the whole Tier-1/Tier-2 surface can be
    // seen and demoed. It is compiled OUT of release builds entirely.

    /// Whether the synthetic recovery feed is active. Persisted so it survives relaunch.
    var isDemoRecovery: Bool {
        get { UserDefaults.standard.bool(forKey: "hk.demoRecovery") }
        set { UserDefaults.standard.set(newValue, forKey: "hk.demoRecovery") }
    }

    /// Flip the demo feed on/off and update the in-memory signals accordingly.
    func setDemoRecovery(_ on: Bool) async {
        isDemoRecovery = on
        if on {
            loadDemoSignals()
        } else if hasRequested {
            await refresh()              // fall back to real Health (likely still empty on Sim)
        } else {
            clearSignals()               // back to the "Connect Apple Health" empty state
        }
    }

    /// Re-apply the demo feed at launch if it was left on.
    func applyDemoRecoveryIfEnabled() {
        if isDemoRecovery { loadDemoSignals() }
    }

    private func clearSignals() {
        latestHRV = nil; hrvBaseline = nil
        latestRestingHR = nil; restingHRBaseline = nil
        lastNightSleepHours = nil; trainedYesterday = false
        latestBodyTempC = nil; bodyTempBaselineC = nil
        latestRespiratoryRate = nil; respiratoryRateBaseline = nil
    }

    /// "Today" numbers that band to a clearly-recovered read (~primed/ready), plus a
    /// bodyweight trend so the DATA tab has something to draw too.
    private func loadDemoSignals() {
        latestHRV = 72;        hrvBaseline = 61
        latestRestingHR = 53;  restingHRBaseline = 57
        lastNightSleepHours = 7.8
        latestBodyTempC = 36.4; bodyTempBaselineC = 36.5      // a touch below baseline → small credit
        latestRespiratoryRate = 14.2; respiratoryRateBaseline = 14.6
        trainedYesterday = false
        if bodyweight.isEmpty { bodyweight = Self.demoBodyweight() }
    }

    private static func demoBodyweight() -> [BodyweightSample] {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        return (0...28).reversed().compactMap { k in
            guard let d = cal.date(byAdding: .day, value: -k, to: today) else { return nil }
            let t = Double(28 - k)
            let lb = 181.5 - t * 0.06 + sin(t / 4) * 0.5   // slow recomp drift, small daily wiggle
            return BodyweightSample(date: d, pounds: (lb * 10).rounded() / 10)
        }
    }

    /// 14-ish days of believable HRV / resting-HR / sleep for the Recovery trend charts.
    private static func demoSeries(days: Int) -> RecoverySeries {
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        var hrv: [DatedValue] = [], rhr: [DatedValue] = [], slp: [DatedValue] = []
        var temp: [DatedValue] = [], resp: [DatedValue] = []
        for k in (0...days).reversed() {
            guard let d = cal.date(byAdding: .day, value: -k, to: today) else { continue }
            let t = Double(days - k)
            hrv.append(.init(date: d, value: (60 + 9 * sin(t / 2.3) + t * 0.5).rounded()))
            rhr.append(.init(date: d, value: (56 - 1.5 * sin(t / 2.0) - t * 0.08).rounded()))
            let s = 7.1 + 0.7 * sin(t / 1.7 + 1)
            slp.append(.init(date: d, value: (s * 10).rounded() / 10))
            temp.append(.init(date: d, value: ((36.5 + 0.12 * sin(t / 2.6)) * 10).rounded() / 10))
            resp.append(.init(date: d, value: ((14.6 + 0.5 * sin(t / 2.1)) * 10).rounded() / 10))
        }
        return RecoverySeries(hrv: hrv, restingHR: rhr, sleepHours: slp, bodyTempC: temp, respiratoryRate: resp)
    }
#endif

    // MARK: Reads

    private func loadBodyweight() async {
        let start = Calendar.current.date(byAdding: .day, value: -180, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: bodyMass, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
            limit: 400
        )
        guard let samples = try? await descriptor.result(for: store) else { return }
        bodyweight = samples.map {
            BodyweightSample(date: $0.startDate, pounds: $0.quantity.doubleValue(for: .pound()))
        }
    }

    /// Resting HR = the day's LOWEST heart rate (the overnight low), matching how rings like Oura
    /// report resting HR — and crucially excluding the daytime Apple-Watch readings that inflate
    /// Apple's own "Resting Heart Rate" metric. Computed efficiently as a daily-min statistic over
    /// raw heart rate (no giant raw-sample fetch), and source-agnostic (the low is the low whether
    /// it came from a ring or a watch). Falls back to Apple's restingHeartRate if no HR data exists.
    private func loadResting() async {
        let cal = Calendar.current
        guard let start = cal.date(byAdding: .day, value: -14, to: .now) else { return }
        let unit = HKUnit.count().unitDivided(by: .minute())
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: heartRate, predicate: HKQuery.predicateForSamples(withStart: start, end: nil)),
            options: .discreteMin,
            anchorDate: cal.startOfDay(for: .now),
            intervalComponents: DateComponents(day: 1)
        )
        guard let collection = try? await descriptor.result(for: store) else {
            await loadRestingFromSummary(); return
        }
        var mins: [Double] = []
        collection.statistics().forEach { stat in
            if let m = stat.minimumQuantity()?.doubleValue(for: unit), m > 0 { mins.append(m) }
        }
        guard let today = mins.last else { await loadRestingFromSummary(); return }
        latestRestingHR = today
        let prior = mins.dropLast()                                  // baseline = your norm, today excluded
        restingHRBaseline = prior.isEmpty ? mins.reduce(0, +) / Double(mins.count)
                                          : prior.reduce(0, +) / Double(prior.count)
    }

    /// Fallback for devices that write a daily Resting Heart Rate summary but not raw heart rate.
    private func loadRestingFromSummary() async {
        let start = Calendar.current.date(byAdding: .day, value: -14, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: restingHR, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 60
        )
        guard let samples = try? await descriptor.result(for: store), !samples.isEmpty else { return }
        let unit = HKUnit.count().unitDivided(by: .minute())
        let owned = singleSourcePerDay(samples)
        latestRestingHR = mostRecentDayAverage(owned, unit: unit)
        restingHRBaseline = baseline(of: owned, unit: unit)
    }

    /// Keep one source per day for a point-metric series, newest-first (for `mostRecentDayAverage`).
    private func singleSourcePerDay(_ samples: [HKQuantitySample]) -> [HKQuantitySample] {
        let cal = Calendar.current
        return dominantSourcePerDay(samples, day: { cal.startOfDay(for: $0.startDate) }, weight: { _ in 1 })
            .sorted { $0.startDate > $1.startDate }
    }

    /// Dedupe across wearables. When two devices (e.g. an Apple Watch and an Oura ring) both
    /// record the same metric, HealthKit returns BOTH sample sets — averaging would blend two
    /// methodologies (overnight ring vs daytime watch) and, for sleep, SUMMING would double-count
    /// the night. For each day we keep only the single "dominant" source (the one with the most
    /// weight that day: sample count for point metrics, total duration for sleep), so exactly one
    /// device owns each day. Single-source users are unaffected — their one source always wins.
    private func dominantSourcePerDay<S: HKSample>(_ samples: [S], day: (S) -> Date, weight: (S) -> Double) -> [S] {
        var byDay: [Date: [String: (weight: Double, items: [S])]] = [:]
        for s in samples {
            let d = day(s)
            let src = s.sourceRevision.source.bundleIdentifier
            var sources = byDay[d] ?? [:]
            var entry = sources[src] ?? (0, [])
            entry.weight += weight(s)
            entry.items.append(s)
            sources[src] = entry
            byDay[d] = sources
        }
        return byDay.values.flatMap { sources -> [S] in
            sources.max(by: { $0.value.weight < $1.value.weight })?.value.items ?? []
        }
    }

    /// Mean over the prior days (today excluded) so "today vs baseline" compares
    /// against your norm, not against itself. Falls back to the overall mean.
    private func baseline(of samples: [HKQuantitySample], unit: HKUnit) -> Double? {
        let cal = Calendar.current
        let prior = samples.filter { !cal.isDateInToday($0.startDate) }.map { $0.quantity.doubleValue(for: unit) }
        let pool = prior.isEmpty ? samples.map { $0.quantity.doubleValue(for: unit) } : prior
        return pool.isEmpty ? nil : pool.reduce(0, +) / Double(pool.count)
    }

    /// Average of the most-recent day's samples (samples are sorted newest-first). A single
    /// transient reading — e.g. one low HRV measurement — shouldn't drive readiness, and
    /// this keeps the "today" value consistent with the daily-average trend charts.
    private func mostRecentDayAverage(_ samples: [HKQuantitySample], unit: HKUnit) -> Double? {
        guard let newest = samples.first?.startDate else { return nil }
        let cal = Calendar.current
        let day = cal.startOfDay(for: newest)
        let values = samples
            .filter { cal.startOfDay(for: $0.startDate) == day }
            .map { $0.quantity.doubleValue(for: unit) }
        return values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    private func loadHRV() async {
        let start = Calendar.current.date(byAdding: .day, value: -14, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: hrv, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 200
        )
        guard let samples = try? await descriptor.result(for: store), !samples.isEmpty else { return }
        let unit = HKUnit.secondUnit(with: .milli)
        // NOTE: an "overnight-only" filter was tried to mimic a ring's sleep HRV, but on an Oura
        // setup HRV comes from the Apple Watch (Oura doesn't share HRV) — and the Watch's overnight
        // HRV is noisy AND further from Oura's ring value than its day-average, which made readiness
        // volatile. So we use the full daily average (more stable). True Oura HRV needs the Oura API.
        let owned = singleSourcePerDay(samples)
        latestHRV = mostRecentDayAverage(owned, unit: unit)
        hrvBaseline = baseline(of: owned, unit: unit)
    }

    /// Overnight temperature (°C), most-recent night vs a ~14-day personal baseline — only the
    /// change vs your own norm drives readiness, so the absolute offset doesn't matter. Prefers
    /// the Apple Watch's sleeping wrist temperature (Series 8+); falls back to a generic body-
    /// temperature source (a ring/thermometer that writes it). Note: Oura does NOT share temp to
    /// Apple Health, so for ring-only users this stays empty and the driver simply doesn't appear.
    private func loadBodyTemp() async {
        if await loadTemp(from: wristTemp) { return }
        if await loadTemp(from: bodyTemp) { return }
        latestBodyTempC = nil; bodyTempBaselineC = nil
    }

    /// Reads one temperature type → latest-day value + baseline. Returns false (no data) so the
    /// caller can fall back to another source. Types aren't mixed (wrist ≈ 35°C vs body ≈ 37°C).
    private func loadTemp(from type: HKQuantityType) async -> Bool {
        let start = Calendar.current.date(byAdding: .day, value: -14, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 60
        )
        guard let samples = try? await descriptor.result(for: store), !samples.isEmpty else { return false }
        let unit = HKUnit.degreeCelsius()
        let owned = singleSourcePerDay(samples)
        guard let latest = mostRecentDayAverage(owned, unit: unit) else { return false }
        latestBodyTempC = latest
        bodyTempBaselineC = baseline(of: owned, unit: unit)
        return true
    }

    /// Overnight respiratory rate (breaths/min), most-recent day vs a ~14-day baseline.
    private func loadRespiratory() async {
        let start = Calendar.current.date(byAdding: .day, value: -14, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: respiratory, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 200
        )
        guard let samples = try? await descriptor.result(for: store), !samples.isEmpty else {
            latestRespiratoryRate = nil; respiratoryRateBaseline = nil; return
        }
        let unit = HKUnit.count().unitDivided(by: .minute())
        let owned = singleSourcePerDay(samples)
        latestRespiratoryRate = mostRecentDayAverage(owned, unit: unit)
        respiratoryRateBaseline = baseline(of: owned, unit: unit)
    }

    private func loadTrainedYesterday() async {
        // Yesterday ONLY (start-of-yesterday … start-of-today). The old 36h window caught
        // today's workout too, so logging today's session dropped today's readiness for
        // the work you just did. Readiness is an overnight-recovery read — today's
        // training shouldn't change it.
        let cal = Calendar.current
        let startOfToday = cal.startOfDay(for: .now)
        guard let yesterdayStart = cal.date(byAdding: .day, value: -1, to: startOfToday) else { return }
        let predicate = HKQuery.predicateForSamples(withStart: yesterdayStart, end: startOfToday)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 20
        )
        guard let workouts = try? await descriptor.result(for: store) else { return }
        trainedYesterday = workouts.contains { $0.duration >= 600 }   // any session ≥ 10 min yesterday
    }

    // MARK: Nutrition

    /// Today's nutrition for the coach: Tonnage Fuel's shared status when it's there,
    /// otherwise whatever any other nutrition app wrote to HealthKit today. nil when
    /// neither has anything — the coach then simply says nothing about food.
    func coachNutrition() async -> CoachNutrition? {
        if let status = FuelBridge.readFuelStatus() { return CoachNutrition(status) }
        return await loadTodayNutrition()
    }

    /// FALLBACK ONLY — today's dietary totals summed from HealthKit. There are no targets
    /// here (HealthKit doesn't store goals), just what's been eaten.
    func loadTodayNutrition() async -> CoachNutrition? {
        guard isAvailable else { return nil }
        let predicate = HKQuery.predicateForSamples(withStart: Calendar.current.startOfDay(for: .now), end: nil)
        let kcal = await sumToday(dietaryEnergy, unit: .kilocalorie(), predicate: predicate)
        let protein = await sumToday(dietaryProtein, unit: .gram(), predicate: predicate)
        let carbs = await sumToday(dietaryCarbs, unit: .gram(), predicate: predicate)
        let fat = await sumToday(dietaryFat, unit: .gram(), predicate: predicate)
        guard kcal != nil || protein != nil || carbs != nil || fat != nil else { return nil }
        return CoachNutrition(caloriesConsumed: kcal, proteinConsumedG: protein,
                              carbsConsumedG: carbs, fatConsumedG: fat,
                              source: "Apple Health")
    }

    private func sumToday(_ type: HKQuantityType, unit: HKUnit, predicate: NSPredicate) async -> Double? {
        let descriptor = HKStatisticsQueryDescriptor(
            predicate: .quantitySample(type: type, predicate: predicate),
            options: .cumulativeSum
        )
        guard let stats = try? await descriptor.result(for: store),
              let sum = stats.sumQuantity() else { return nil }
        return sum.doubleValue(for: unit)
    }

    // MARK: Recovery trend series (for the Recovery screen)

    /// Daily HRV / resting-HR / sleep over the last `days`, bucketed by calendar day.
    func recoverySeries(days: Int = 14) async -> RecoverySeries {
#if DEBUG
        if isDemoRecovery { return Self.demoSeries(days: days) }
#endif
        guard isAvailable else { return RecoverySeries() }
        let cal = Calendar.current
        let start = cal.date(byAdding: .day, value: -days, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        return RecoverySeries(
            hrv: await dailyAverage(of: hrv, unit: .secondUnit(with: .milli), predicate: predicate, cal: cal),
            restingHR: await dailyAverage(of: restingHR, unit: .count().unitDivided(by: .minute()), predicate: predicate, cal: cal),
            sleepHours: await dailySleepHours(predicate: predicate, cal: cal),
            bodyTempC: await tempSeries(predicate: predicate, cal: cal),
            respiratoryRate: await dailyAverage(of: respiratory, unit: .count().unitDivided(by: .minute()), predicate: predicate, cal: cal)
        )
    }

    /// Temperature trend, preferring the Apple Watch's sleeping wrist temperature, falling back to
    /// generic body temperature — matching what `loadBodyTemp` scores.
    private func tempSeries(predicate: NSPredicate, cal: Calendar) async -> [DatedValue] {
        let wrist = await dailyAverage(of: wristTemp, unit: .degreeCelsius(), predicate: predicate, cal: cal)
        if !wrist.isEmpty { return wrist }
        return await dailyAverage(of: bodyTemp, unit: .degreeCelsius(), predicate: predicate, cal: cal)
    }

    private func dailyAverage(of type: HKQuantityType, unit: HKUnit, predicate: NSPredicate, cal: Calendar) async -> [DatedValue] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.quantitySample(type: type, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
            limit: 4000
        )
        guard let samples = try? await descriptor.result(for: store) else { return [] }
        // One source per day so a second wearable doesn't blend into the trend.
        let owned = dominantSourcePerDay(samples, day: { cal.startOfDay(for: $0.startDate) }, weight: { _ in 1 })
        var sums: [Date: (total: Double, count: Int)] = [:]
        for s in owned {
            let day = cal.startOfDay(for: s.startDate)
            let v = s.quantity.doubleValue(for: unit)
            let cur = sums[day] ?? (0, 0)
            sums[day] = (cur.total + v, cur.count + 1)
        }
        return sums.keys.sorted().map { DatedValue(date: $0, value: sums[$0]!.total / Double(sums[$0]!.count)) }
    }

    /// Last night's sleep split into deep / REM / core, using the same +6h wake-day anchor
    /// and recency/min-duration guard as the readiness sleep input (so a nap or stale night
    /// doesn't masquerade as last night). Returns nil if there's no plausible recent night.
    func lastNightSleepStages() async -> SleepStages? {
#if DEBUG
        if isDemoRecovery { return SleepStages(deep: 1.4, rem: 1.8, core: 4.6) }   // ~7.8h, matches demo
#endif
        guard isAvailable, hasRequested else { return nil }
        let cal = Calendar.current
        let start = cal.date(byAdding: .hour, value: -36, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: sleep, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
            limit: HKObjectQueryNoLimit
        )
        guard let samples = try? await descriptor.result(for: store) else { return nil }
        // One source per night before tallying stages, so a second wearable doesn't double them.
        let stageValues: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue
        ]
        let owned = dominantSourcePerDay(samples.filter { stageValues.contains($0.value) },
                                         day: { cal.startOfDay(for: $0.endDate.addingTimeInterval(6 * 3600)) },
                                         weight: { $0.endDate.timeIntervalSince($0.startDate) })
        var byDay: [Date: SleepStages] = [:]
        for s in owned {
            let day = cal.startOfDay(for: s.endDate.addingTimeInterval(6 * 3600))
            let hours = s.endDate.timeIntervalSince(s.startDate) / 3600
            var stages = byDay[day] ?? SleepStages()
            switch s.value {
            case HKCategoryValueSleepAnalysis.asleepDeep.rawValue: stages.deep += hours
            case HKCategoryValueSleepAnalysis.asleepREM.rawValue:  stages.rem += hours
            case HKCategoryValueSleepAnalysis.asleepCore.rawValue,
                 HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue: stages.core += hours
            default: break
            }
            byDay[day] = stages
        }
        guard let day = byDay.keys.max(), let stages = byDay[day], stages.total >= 3,
              cal.isDateInToday(day) || cal.isDateInYesterday(day) else { return nil }
        return stages
    }

    private func dailySleepHours(predicate: NSPredicate, cal: Calendar) async -> [DatedValue] {
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: sleep, predicate: predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .forward)],
            limit: HKObjectQueryNoLimit
        )
        guard let samples = try? await descriptor.result(for: store) else { return [] }
        let asleep: Set<Int> = [
            HKCategoryValueSleepAnalysis.asleepUnspecified.rawValue,
            HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            HKCategoryValueSleepAnalysis.asleepREM.rawValue
        ]
        // Keep one source per night BEFORE summing — otherwise a ring + a watch both logging the
        // same night would sum to ~double the real sleep. Dominance = most asleep-hours that night.
        let owned = dominantSourcePerDay(samples.filter { asleep.contains($0.value) },
                                         day: { cal.startOfDay(for: $0.endDate.addingTimeInterval(6 * 3600)) },
                                         weight: { $0.endDate.timeIntervalSince($0.startDate) })
        var secs: [Date: Double] = [:]
        for s in owned {
            // Attribute to the wake-up day. Apple Watch records a single night as many
            // stage samples — some end before midnight, some after. Bucketing by raw
            // `startOfDay(endDate)` splits one night across two calendar days. Shifting
            // by +6h re-anchors the "day" at 18:00 so the whole night lands on the day
            // it ended, and afternoon naps still attribute to the same day.
            let day = cal.startOfDay(for: s.endDate.addingTimeInterval(6 * 3600))
            secs[day, default: 0] += s.endDate.timeIntervalSince(s.startDate)
        }
        return secs.keys.sorted().map { DatedValue(date: $0, value: secs[$0]! / 3600) }
    }

    private func loadSleep() async {
        // Bucket the last 36h of sleep the SAME way the Recovery chart does
        // (`dailySleepHours`, +6h wake-day anchor) and take the most recent day, rather
        // than summing every asleep sample in the window. The old raw sum folded
        // yesterday's nap into last night, so the number driving readiness could diverge
        // from the one shown on the chart. Sharing the bucketing keeps them in lockstep.
        let cal = Calendar.current
        let start = cal.date(byAdding: .hour, value: -36, to: .now)
        let predicate = HKQuery.predicateForSamples(withStart: start, end: nil)
        let byDay = await dailySleepHours(predicate: predicate, cal: cal)
        // Only trust the most-recent bucket if it plausibly IS last night: anchored to
        // today/yesterday and a real sleep, not a short afternoon nap or a stale partial.
        // Otherwise drop sleep from readiness rather than feeding it a wrong number.
        guard let latest = byDay.last, latest.value >= 3,
              cal.isDateInToday(latest.date) || cal.isDateInYesterday(latest.date) else {
            lastNightSleepHours = nil
            return
        }
        lastNightSleepHours = latest.value
    }

    // MARK: Writes

    /// False when Health didn't take it (no write access, Health unavailable).
    @discardableResult
    func saveBodyMass(pounds: Double, date: Date = .now) async -> Bool {
        guard isAvailable, pounds > 0 else { return false }
        let quantity = HKQuantity(unit: .pound(), doubleValue: pounds)
        let sample = HKQuantitySample(type: bodyMass, quantity: quantity, start: date, end: date)
        do { try await store.save(sample) } catch { return false }
        await loadBodyweight()
        return true
    }

    /// True only if the workout actually reached Health — returns false when write access
    /// was denied or the write failed, so callers don't claim a save that didn't happen.
    @discardableResult
    func saveWorkout(activityType: HKWorkoutActivityType, start: Date, end: Date, energyKcal: Double?,
                     metadata: [String: Any]? = nil) async -> Bool {
        guard isAvailable, end > start else { return false }
        // HealthKit hard-caps sample durations (4 days for active energy) and raises an
        // uncatchable NSException past that — clamp so no caller can ever trip it.
        let end = min(end, start.addingTimeInterval(12 * 3600))
        // Workout write status IS reliable (unlike reads) — don't claim success if denied.
        guard store.authorizationStatus(for: HKObjectType.workoutType()) != .sharingDenied else { return false }
        let configuration = HKWorkoutConfiguration()
        configuration.activityType = activityType
        let builder = HKWorkoutBuilder(healthStore: store, configuration: configuration, device: .local())
        do {
            try await builder.beginCollection(at: start)
            if let metadata, !metadata.isEmpty {
                try await builder.addMetadata(metadata)
            }
            if let energyKcal, energyKcal > 0 {
                // One sample per calendar day, split by time, so a session that crosses
                // midnight never writes an energy sample spanning two days.
                let total = end.timeIntervalSince(start)
                let samples = Self.dayPieces(start: start, end: end).map { piece in
                    HKQuantitySample(type: activeEnergy,
                                     quantity: HKQuantity(unit: .kilocalorie(),
                                                          doubleValue: energyKcal * piece.duration / total),
                                     start: piece.start, end: piece.end)
                }
                try await builder.addSamples(samples)
            }
            try await builder.endCollection(at: end)
            _ = try await builder.finishWorkout()
            return true
        } catch {
            return false   // SwiftData still has it; Health just didn't get it.
        }
    }

    /// `start…end` cut at each local midnight.
    static func dayPieces(start: Date, end: Date) -> [DateInterval] {
        let calendar = Calendar.current
        var pieces: [DateInterval] = []
        var cursor = start
        while cursor < end {
            let nextMidnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: cursor))
                ?? end
            let next = min(end, nextMidnight)
            pieces.append(DateInterval(start: cursor, end: next))
            cursor = next
        }
        return pieces
    }

    /// Convenience for a finished lifting session. Skips the write if the Watch already
    /// logged this session to Health (so the watch + phone don't double-write), reporting
    /// success either way since the workout IS in Health.
    ///
    /// `meta` stamps the workout with the session's own numbers (name, tonnage, sets, reps,
    /// block/week, deload, top-set RPE) under `HealthMetadataKeys` — Tonnage Fuel reads them
    /// straight off the HealthKit workout to size the post-lift meal.
    @discardableResult
    func saveLiftingSession(start: Date, end: Date, meta: LiftSessionMeta? = nil) async -> Bool {
        if await hasOwnWorkout(type: .traditionalStrengthTraining, from: start, to: end) { return true }
        let minutes = max(1, end.timeIntervalSince(start) / 60)
        return await saveWorkout(activityType: .traditionalStrengthTraining, start: start, end: end,
                                 energyKcal: minutes * 5,   // rough estimate
                                 metadata: Self.liftMetadata(meta))
    }

    /// Brand name on every Tonnage lift workout, plus the session's custom keys when known.
    static func liftMetadata(_ meta: LiftSessionMeta?) -> [String: Any] {
        var md: [String: Any] = [HKMetadataKeyWorkoutBrandName: HealthMetadataKeys.brandName]
        if let meta { md.merge(meta.metadata) { _, new in new } }
        return md
    }

    /// Convenience for a logged MOVE activity.
    @discardableResult
    func saveActivity(_ activity: Activity) async -> Bool {
        let end = activity.date
        let start = end.addingTimeInterval(-Double(max(1, activity.durationMinutes)) * 60)
        return await saveWorkout(activityType: activity.kind.hkActivityType,
                                 start: start, end: end,
                                 energyKcal: Double(activity.durationMinutes) * activity.kind.kcalPerMinute)
    }

    /// Whether Tonnage (phone OR Watch) already wrote a workout of `type` overlapping this
    /// window — prevents the Watch's live session and the phone's "Save to Health" button
    /// from both logging the same strength session.
    private func hasOwnWorkout(type: HKWorkoutActivityType, from start: Date, to end: Date) async -> Bool {
        guard isAvailable else { return false }
        let pad: TimeInterval = 60 * 60
        let predicate = HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-pad),
                                                    end: end.addingTimeInterval(pad))
        let descriptor = HKSampleQueryDescriptor(predicates: [.workout(predicate)],
                                                 sortDescriptors: [], limit: 50)
        guard let workouts = try? await descriptor.result(for: store) else { return false }
        return workouts.contains {
            $0.workoutActivityType == type &&
            $0.sourceRevision.source.bundleIdentifier.hasPrefix("com.dwayne.tonnage")
        }
    }

    // MARK: Import external workouts

    /// Why an import finished with nothing to show. HealthKit never reveals read
    /// authorization, so a denied read and an empty Health store look identical from a
    /// query — but if we can't see even the workouts Tonnage itself wrote, read is off.
    enum ImportOutcome: Sendable, Equatable {
        case imported(Int)
        case nothingNew
        /// The query returned no workouts whatsoever — almost certainly denied read access.
        case noWorkoutsVisible
        case unavailable
    }


    /// Pulls workouts logged by OTHER apps (Apple Workout app, etc.) from Health and
    /// records them as MOVE activities. Skips Tonnage's own workouts, strength work
    /// (that lives in TRAIN), anything already imported (by HK UUID), and anything that
    /// looks like a session the user already logged by hand (same kind, near the same
    /// time). Returns the number newly imported so callers can give feedback.
    /// `forgettingSeen` clears the imported-UUID memory first. An earlier build marked
    /// workouts as seen even when the save failed, permanently suppressing them; this is the
    /// way back for anyone whose list was poisoned before that was fixed.
    @discardableResult
    func importExternalWorkouts(into context: ModelContext,
                                forgettingSeen: Bool = false) async -> ImportOutcome {
        guard isAvailable, hasRequested else { return .unavailable }
        if forgettingSeen { UserDefaults.standard.removeObject(forKey: "hk.importedWorkouts") }
        // 90-day window (vs 30) so a fresh install backfills recent history, with a higher
        // cap for heavy users — paired with the save-gated "seen" set below so nothing is
        // silently dropped and never retried.
        let lookback = Calendar.current.date(byAdding: .day, value: -90, to: .now) ?? .now
        let predicate = HKQuery.predicateForSamples(withStart: lookback, end: nil)
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(predicate)],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)],
            limit: 200
        )
        guard let workouts = try? await descriptor.result(for: store) else { return .unavailable }
        // Not even our own strength sessions came back — read access is denied, not empty.
        if workouts.isEmpty { return .noWorkoutsVisible }

        let key = "hk.importedWorkouts"
        let alreadySeen = forgettingSeen ? Set<String>()
                                         : Set(UserDefaults.standard.stringArray(forKey: key) ?? [])

        // Existing MOVE activities in range — used to skip a workout the user already
        // logged manually (the manual entry mirrors to Health under our own bundle ID and
        // is skipped, but the ORIGINAL third-party workout would otherwise re-add it).
        let existing = (try? context.fetch(
            FetchDescriptor<Activity>(predicate: #Predicate { $0.date >= lookback })
        )) ?? []
        let tolerance: TimeInterval = 30 * 60

        var newlySeen = Set<String>()          // only UUIDs we successfully resolve this run
        var inserted: [Activity] = []

        for workout in workouts {
            let id = workout.uuid.uuidString
            guard !alreadySeen.contains(id), !newlySeen.contains(id) else { continue }
            // Our own workouts + strength work are deterministic skips — safe to remember.
            if workout.sourceRevision.source.bundleIdentifier.hasPrefix("com.dwayne.tonnage") {
                newlySeen.insert(id); continue
            }
            if Self.isStrengthWorkout(workout.workoutActivityType) {
                newlySeen.insert(id); continue
            }
            let (name, kind) = Self.mapped(workout.workoutActivityType)
            // Fuzzy de-dupe against manually-logged + already-inserted activities.
            let isDuplicate = (existing + inserted).contains { a in
                a.kind == kind && abs(a.date.timeIntervalSince(workout.startDate)) < tolerance
            }
            if isDuplicate { newlySeen.insert(id); continue }

            let minutes = max(1, Int((workout.duration / 60).rounded()))
            // Capture the workout's measured distance + active calories so the detail card has
            // real numbers (these were never imported before). Distance covers walk/run + cycling.
            let activity = Activity(name: name, kind: kind, durationMinutes: minutes,
                                    distanceMiles: Self.miles(of: workout),
                                    activeCalories: Self.kcal(of: workout),
                                    detail: "Imported from Apple Health", date: workout.startDate)
            context.insert(activity)
            inserted.append(activity)
            newlySeen.insert(id)
        }

        // Backfill: activities imported by older builds stored only duration. Match each one
        // missing distance/calories to its workout (same kind, ~same start) and fill the gaps,
        // so existing history gets the numbers without a delete + re-import.
        var didEnrich = false
        let enrichable = existing.filter {
            $0.detail == "Imported from Apple Health" && ($0.distanceMiles == nil || $0.activeCalories == nil)
        }
        for activity in enrichable {
            guard let w = workouts.first(where: { wk in
                Self.mapped(wk.workoutActivityType).kind == activity.kind &&
                abs(wk.startDate.timeIntervalSince(activity.date)) < 90
            }) else { continue }
            if activity.distanceMiles == nil, let m = Self.miles(of: w) { activity.distanceMiles = m; didEnrich = true }
            if activity.activeCalories == nil, let c = Self.kcal(of: w) { activity.activeCalories = c; didEnrich = true }
        }

        // Only remember this batch once the save actually succeeds. A swallowed failure
        // used to mark workouts "seen" anyway, permanently suppressing them — instead we
        // roll back and persist nothing, so the next run retries cleanly.
        if !inserted.isEmpty || didEnrich {
            do {
                try context.save()
            } catch {
                context.rollback()
                return .unavailable
            }
        }
        UserDefaults.standard.set(Array(alreadySeen.union(newlySeen)), forKey: key)
        return inserted.isEmpty ? .nothingNew : .imported(inserted.count)
    }

    /// Lifting workouts belong in TRAIN (logged with sets), never imported into MOVE.
    private static func isStrengthWorkout(_ type: HKWorkoutActivityType) -> Bool {
        type == .traditionalStrengthTraining || type == .functionalStrengthTraining
    }

    /// Distance in miles for a workout. Tries the workout's own total first (reliable for
    /// Apple-created workouts) then per-type statistics. Nil if zero/unavailable.
    private static func miles(of w: HKWorkout) -> Double? {
        let q = w.totalDistance
            ?? w.statistics(for: HKQuantityType(.distanceWalkingRunning))?.sumQuantity()
            ?? w.statistics(for: HKQuantityType(.distanceCycling))?.sumQuantity()
        guard let d = q?.doubleValue(for: .mile()), d > 0 else { return nil }
        return (d * 100).rounded() / 100
    }

    /// Active calories (kcal) for a workout — workout total first, then statistics. Nil if zero.
    private static func kcal(of w: HKWorkout) -> Int? {
        let q = w.totalEnergyBurned
            ?? w.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()
        guard let c = q?.doubleValue(for: .kilocalorie()), c > 0 else { return nil }
        return Int(c.rounded())
    }

    private static func mapped(_ type: HKWorkoutActivityType) -> (name: String, kind: ActivityKind) {
        switch type {
        case .walking:                                                  ("Walk", .walk)
        case .hiking:                                                   ("Hike", .walk)
        case .running:                                                  ("Run", .sport)
        case .cycling:                                                  ("Bike", .bike)
        case .stairClimbing, .stairs, .stepTraining:                    ("Stairs", .stairMaster)
        case .traditionalStrengthTraining, .functionalStrengthTraining, .crossTraining: ("Strength", .sport)
        case .highIntensityIntervalTraining:                            ("HIIT", .sport)
        case .coreTraining:                                             ("Core", .sport)
        case .flexibility, .cooldown, .preparationAndRecovery:          ("Mobility", .mobility)
        case .yoga, .mindAndBody:                                       ("Yoga", .mobility)
        case .pilates:                                                  ("Pilates", .mobility)
        case .swimming:                                                 ("Swim", .sport)
        case .rowing:                                                   ("Row", .sport)
        case .elliptical:                                               ("Elliptical", .sport)
        case .golf:                                                     ("Golf", .sport)
        case .tennis:                                                   ("Tennis", .sport)
        case .pickleball:                                               ("Pickleball", .sport)
        case .basketball:                                               ("Basketball", .sport)
        case .soccer:                                                   ("Soccer", .sport)
        case .americanFootball:                                         ("Football", .sport)
        case .baseball:                                                 ("Baseball", .sport)
        case .boxing, .kickboxing:                                      ("Boxing", .sport)
        case .dance, .cardioDance:                                      ("Dance", .sport)
        default:                                                        ("Workout", .custom)
        }
    }
}

// MARK: - ActivityKind → HealthKit

extension ActivityKind {
    var hkActivityType: HKWorkoutActivityType {
        switch self {
        case .walk, .weightedVestWalk: .walking
        case .stadiumStairs, .stairMaster: .stairClimbing
        case .bike: .cycling
        case .sport: .other
        case .mobility: .flexibility
        case .recovery: .preparationAndRecovery
        case .custom: .other
        }
    }

    var kcalPerMinute: Double {
        switch self {
        case .walk: 4
        case .weightedVestWalk: 6
        case .stadiumStairs, .stairMaster: 9
        case .bike: 8
        case .sport: 7
        case .mobility, .recovery: 3
        case .custom: 5
        }
    }
}
