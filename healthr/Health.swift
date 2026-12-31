import Foundation
import Observation
#if os(iOS)
import HealthKit
#endif

/// What Apple Health is asked for, one permission each. Blood pressure and the other vitals are never asked for.
enum HealthKind: String, CaseIterable {
    case food, sleep, steps, weight, workouts

    var title: String {
        switch self {
        case .food: return "Food: energy, protein, carbs, fat"
        case .sleep: return "Sleep"
        case .steps: return "Steps"
        case .weight: return "Weight"
        case .workouts: return "Workouts"
        }
    }

    /// Nil for the number that comes from the app's own diary.
    init?(_ metric: Metric) {
        switch metric {
        case .protein, .kcal: self = .food
        case .sleep, .asleep: self = .sleep
        case .steps: self = .steps
        case .weight: self = .weight
        case .meals: return nil
        }
    }
}

struct Workout: Codable, Equatable {
    var start: Date
    var type: String
    var minutes: Double
    var kcal: Double?
    var km: Double?
}

/// What was read from Apple Health, by day.
struct HealthDays: Equatable {
    var food: [String: Macros] = [:]
    var sleep: DayValues = [:]
    var asleep: DayValues = [:]
    var steps: DayValues = [:]
    var weight: DayValues = [:]
    var workouts: [Workout] = []
}

/// Where each number comes from. With no Hermes, no home store and no Apple Health, Home is the demo, with invented history.
struct Figures {
    var health: HealthDays
    var reads: Set<HealthKind>
    var snapshot: Snapshot
    var now = Date()
    var calendar = Calendar.current
    /// False when a read of Apple Health failed, as it does while the iPhone is locked.
    var complete = true
    /// False while the diary is the demo's, whose meals are invented.
    var real = false
    /// The first day this app counts the person's food, when it does.
    var countsFrom: String?

    var demo: Bool { !real && reads.isEmpty }

    /// One source for a day, never a sum, so that a meal in both is counted once. Apple Health holds other
    /// apps' food only; it counts until this app counts the person's food, and the diary does from then on.
    func food(on day: Date) -> Macros? {
        food(dayKey(day, calendar: calendar),
             diary: snapshot.meals(on: day, calendar: calendar).isEmpty ? nil : snapshot.eaten(on: day, calendar: calendar))
    }

    private func food(_ day: String, diary: Macros?) -> Macros? {
        let others = reads.contains(.food) ? health.food[day] : nil
        if let countsFrom, day >= countsFrom { return diary ?? others }
        return others ?? diary
    }

    /// Whether the day's food shown is another app's, and so does not include the diary's meals.
    func foodIsAnothers(on day: Date) -> Bool {
        let key = dayKey(day, calendar: calendar)
        guard reads.contains(.food), health.food[key] != nil else { return false }
        if let countsFrom, key >= countsFrom { return snapshot.meals(on: day, calendar: calendar).isEmpty }
        return true
    }

    func values(_ metric: Metric) -> DayValues {
        var values: DayValues = demo ? Figures.invented(metric, now: now, calendar: calendar) : [:]
        switch metric {
        case .protein, .kcal:
            let part: Macro = metric == .kcal ? .kcal : .protein
            var diary: [String: Macros] = [:]
            for entry in snapshot.entries where entry.kind == "meal" {
                let day = dayKey(entry.time, calendar: calendar)
                diary[day] = (diary[day] ?? Macros()) + Macros(values: entry.values)
            }
            for day in Set(diary.keys).union(reads.contains(.food) ? Array(health.food.keys) : []) {
                values[day] = food(day, diary: diary[day]).map { Double($0[part]) }
            }
        case .meals:
            // A day without a meal counts as none, from the first day the diary has one.
            guard let first = snapshot.entries.filter({ $0.kind == "meal" }).map(\.time).min() else { return values }
            var day = first
            while calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) {
                values[dayKey(day, calendar: calendar)] = Double(snapshot.meals(on: day, calendar: calendar).count)
                guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                day = next
            }
        case .sleep: if reads.contains(.sleep) { values = health.sleep }
        case .asleep: if reads.contains(.sleep) { values = health.asleep }
        case .steps: if reads.contains(.steps) { values = health.steps }
        case .weight: if reads.contains(.weight) { values = health.weight }
        }
        return values
    }

    /// The goal that counted, with invented ones in the demo where the person has set none.
    func target(_ metric: Metric, on day: Date) -> Target? {
        if let found = snapshot.target(metric, on: day, calendar: calendar) { return found }
        guard demo else { return nil }
        switch metric {
        // The demo's food goal is set the day before, so its invented history is judged by today's.
        case .protein, .kcal: return snapshot.target(metric, on: now, calendar: calendar)
        case .sleep: return Target(value: 7.75, atLeast: true)
        case .asleep: return Target(value: 23.25, atLeast: false)
        case .steps: return Target(value: 9000, atLeast: true)
        case .weight: return Target(value: 71.5, atLeast: false)
        case .meals: return Target(value: 3, atLeast: true)
        }
    }

    /// A year of made-up days. Today is left to the diary for food.
    static func invented(_ metric: Metric, now: Date, calendar: Calendar) -> DayValues {
        let pattern: [Double]
        switch metric {
        case .protein: pattern = [92, 108, 74, 115, 101, 88, 69, 112, 97, 118, 104, 83, 111]
        case .kcal: pattern = [2050, 1840, 2210, 1760, 1980, 2120, 2380, 1820, 1890, 2240, 1790, 2020, 1870]
        case .sleep: pattern = [6.6, 7.1, 6.4, 7.8, 7.2, 6.1, 8.0, 7.3, 7.9, 6.9, 7.8, 7.0, 6.5]
        case .asleep: pattern = [23.6, 23.2, 23.9, 23.1, 23.4, 24.2, 24.4, 23.2, 23.1, 23.5, 23.2, 23.7, 24.1]
        case .steps: pattern = [7200, 9400, 6100, 10200, 8800, 11600, 5200, 9100, 7700, 10400, 9600, 6800, 12100]
        case .weight, .meals: pattern = [3, 3, 2, 3, 3, 3, 1, 3, 3, 3, 2, 3, 3]
        }
        var values: DayValues = [:]
        for back in 0...365 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: now) else { continue }
            var value = pattern[back % pattern.count]
            // Falls toward today, with two heavier stretches in the year.
            if metric == .weight { value = 72.3 + Double(back) * 0.01 + (60...90 ~= back || 150...175 ~= back ? 1.2 : 0) }
            if back == 0 && (metric == .protein || metric == .kcal || metric == .meals) { continue }
            values[dayKey(day, calendar: calendar)] = value
        }
        return values
    }
}

/// Asleep intervals from any number of sources, made into nights. A night belongs to the day it ends,
/// running from noon to noon.
func nights(_ intervals: [DateInterval], calendar: Calendar = .current) -> (sleep: DayValues, asleep: DayValues) {
    var merged: [DateInterval] = []
    for interval in intervals.sorted(by: { $0.start < $1.start }) {
        if let last = merged.last, interval.start <= last.end {
            merged[merged.count - 1].end = max(last.end, interval.end)
        } else {
            merged.append(interval)
        }
    }
    var byDay: [String: [DateInterval]] = [:]
    for interval in merged { byDay[dayKey(interval.start.addingTimeInterval(12 * 3600), calendar: calendar), default: []].append(interval) }
    var sleep: DayValues = [:], asleep: DayValues = [:]
    for (day, blocks) in byDay {
        sleep[day] = blocks.reduce(0) { $0 + $1.duration } / 3600
        // Bedtime is where the longest stretch began, so that an evening nap is not taken for it.
        var stretches: [(start: Date, end: Date, slept: TimeInterval)] = []
        for block in blocks {
            if let last = stretches.last, block.start.timeIntervalSince(last.end) < 3600 {
                stretches[stretches.count - 1] = (last.start, block.end, last.slept + block.duration)
            } else {
                stretches.append((block.start, block.end, block.duration))
            }
        }
        guard let main = stretches.max(by: { $0.slept < $1.slept }) else { continue }
        let wake = calendar.startOfDay(for: main.start.addingTimeInterval(12 * 3600))
        asleep[day] = 24 + main.start.timeIntervalSince(wake) / 3600
    }
    return (sleep, asleep)
}

/// One day as the home store gets it. It replaces whatever the store holds for that day.
struct DayUpload: Codable, Equatable {
    var day: String
    /// False while the day is not over.
    var complete: Bool
    var values: [String: Double]
    var workouts: [Workout]?
}

protocol HomeStore: Sendable {
    /// From this day on the app counts the person's food, so the store takes it from here alone.
    func countsFood(from day: String) async throws
    /// A day that holds nothing removes what the store had for it.
    func put(_ days: [DayUpload]) async throws
}

/// `holds` says the store may have numbers of this phone, so that switching the last one off takes the
/// last days back once. True when the store was told something.
@discardableResult
func deliver(_ figures: Figures, allowed: Set<String>, holds: inout Bool, to store: HomeStore) async throws -> Bool {
    let days = uploads(figures, allowed: allowed, withdrawing: holds && allowed.isEmpty)
    if days.isEmpty { return false }
    // Before the send: an answer can be lost after the store kept the days.
    holds = true
    if !allowed.isEmpty, let from = figures.countsFrom { try await store.countsFood(from: from) }
    try await store.put(days)
    holds = !allowed.isEmpty
    return true
}

/// The last 28 full days and today, holding only what the person allowed. Never from the demo, and never
/// after a failed read, since a day replaces the one the store holds. A day that holds nothing is kept, so
/// that the store drops the total of a meal that was the day's only one and is now removed.
func uploads(_ figures: Figures, allowed: Set<String>, days: Int = 28, withdrawing: Bool = false) -> [DayUpload] {
    guard figures.complete, !figures.demo, !allowed.isEmpty || withdrawing else { return [] }
    var figures = figures
    if !figures.real { figures.snapshot.entries = [] }
    let calendar = figures.calendar
    let values = Metric.allCases.filter { allowed.contains($0.rawValue) }.map { ($0.rawValue, figures.values($0)) }
    let today = dayKey(figures.now, calendar: calendar)
    return (fullDays(days, before: figures.now, calendar: calendar) + [figures.now]).map { date in
        let day = dayKey(date, calendar: calendar)
        var upload = DayUpload(day: day, complete: day != today, values: [:], workouts: nil)
        for (name, byDay) in values { upload.values[name] = byDay[day] }
        if allowed.contains(HealthKind.workouts.rawValue) && figures.reads.contains(.workouts) {
            let found = figures.health.workouts.filter { dayKey($0.start, calendar: calendar) == day }
            if !found.isEmpty { upload.workouts = found }
        }
        return upload
    }
}

/// What Apple Health was last given for one meal.
struct WrittenMeal: Codable, Equatable {
    var time: Date
    var values: [String: Double]
}

/// What to change in Apple Health so that it matches the diary. A meal once written follows every
/// correction and removal; a new one is written only while the app counts food (`from`), from that day on.
func mealWrites(_ entries: [Entry], written: [String: WrittenMeal], from: String?,
                calendar: Calendar = .current) -> (save: [String: WrittenMeal], delete: [String]) {
    var save: [String: WrittenMeal] = [:]
    var gone = Set(written.keys)
    for entry in entries where entry.kind == "meal" {
        let id = entry.id.uuidString
        gone.remove(id)
        let meal = WrittenMeal(time: entry.time, values: Macros(values: entry.values).values)
        if let old = written[id] {
            if old != meal { save[id] = meal }
        } else if let from, dayKey(entry.time, calendar: calendar) >= from {
            save[id] = meal
        }
    }
    return (save, gone.sorted())
}

/// The first day since the switch went on that no other app has food for. Nil while every one has.
func firstFreeDay(since: Date, now: Date, taken: Set<String>, calendar: Calendar = .current) -> String? {
    var day = since
    while calendar.startOfDay(for: day) <= calendar.startOfDay(for: now) {
        let key = dayKey(day, calendar: calendar)
        if !taken.contains(key) { return key }
        guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
        day = next
    }
    return nil
}

/// The connection to Apple Health and the person's switches, all off at first.
@MainActor @Observable
final class Health {
    static let shared = Health()

    private(set) var days = HealthDays()
    private var readAll = false
    private(set) var reads: Set<HealthKind>
    /// Metric names and "workouts".
    private(set) var sends: Set<String>
    var problem: String?
    /// The switch "This app counts my food".
    private(set) var counts = UserDefaults.standard.bool(forKey: "healthCounts")
    private(set) var countsFrom = UserDefaults.standard.string(forKey: "healthCountsFrom")
    /// The diary as the app holds it, and whether it is the person's own. Nil when it cannot be read.
    var diary: (@MainActor () -> (snapshot: Snapshot, real: Bool)?)?
    var home: (@MainActor () -> HomeStore?)?
    /// Nil until a home store is connected, so nothing leaves the device.
    var store: HomeStore? { home?() }
    /// Why the last send to the home store failed, for the store's card.
    private(set) var storeProblem: String?

    private init() {
        reads = Set((UserDefaults.standard.stringArray(forKey: "healthReads") ?? []).compactMap(HealthKind.init(rawValue:)))
        sends = Set(UserDefaults.standard.stringArray(forKey: "healthSends") ?? [])
    }

    func setSend(_ name: String, _ on: Bool) {
        if on { sends.insert(name) } else { sends.remove(name) }
        UserDefaults.standard.set(sends.sorted(), forKey: "healthSends")
    }

    private func keepReads() {
        UserDefaults.standard.set(reads.map(\.rawValue).sorted(), forKey: "healthReads")
    }

    /// Brings Apple Health and the home store up to the diary.
    func sync() async {
        guard let diary = diary?() else { return }
        #if os(iOS)
        await writeMeals()
        #endif
        await send(diary.snapshot, real: diary.real)
    }

    private func send(_ snapshot: Snapshot, real: Bool) async {
        guard let store else { return }
        let from = real ? countsFrom : nil
        let figures = Figures(health: days, reads: reads, snapshot: snapshot, complete: readAll, real: real, countsFrom: from)
        var holds = UserDefaults.standard.bool(forKey: "healthSent")
        defer { UserDefaults.standard.set(holds, forKey: "healthSent") }
        do {
            if try await deliver(figures, allowed: sends, holds: &holds, to: store) { storeProblem = nil }
        } catch {
            // Shown on the store's card and not as an alert: the app works offline.
            storeProblem = error.localizedDescription
        }
    }

    #if os(iOS)
    fileprivate let health = HKHealthStore()
    private var observers: [HKObserverQuery] = []
    var available: Bool { HKHealthStore.isHealthDataAvailable() }

    private var writing: Task<Void, Never>?
    /// Marks this app's own samples with the meal they come from.
    private static let mealKey = "healthrMeal"
    private static let nutrients: [(part: Macro, id: HKQuantityTypeIdentifier, unit: HKUnit)] = [
        (.kcal, .dietaryEnergyConsumed, .kilocalorie()), (.protein, .dietaryProtein, .gram()),
        (.carbs, .dietaryCarbohydrates, .gram()), (.fat, .dietaryFatTotal, .gram()),
    ]

    func setCounting(_ on: Bool) async {
        if on {
            guard available else { problem = "This device has no Apple Health."; return }
            let food = types(.food)
            do {
                try await health.requestAuthorization(toShare: Set(food), read: Set(food))
            } catch {
                problem = "Apple Health could not be asked: \(error.localizedDescription)"
                return
            }
            guard mayWriteFood else { return }
            // The first day is looked for again, so that days logged elsewhere meanwhile are not written twice.
            UserDefaults.standard.set(Date(), forKey: "healthCountsSince")
        }
        counts = on
        keep(countsFrom: nil)
        UserDefaults.standard.set(on, forKey: "healthCounts")
        if on {
            await turnOn(.food)
            await sync()
        }
    }

    private func keep(countsFrom day: String?) {
        countsFrom = day
        UserDefaults.standard.set(day, forKey: "healthCountsFrom")
    }

    private var mayWriteFood: Bool {
        let may = types(.food).allSatisfy { health.authorizationStatus(for: $0) == .sharingAuthorized }
        if !may { problem = "healthr may not save food. Allow energy, protein, carbs and fat in the Health app." }
        return may
    }

    private var written: [String: WrittenMeal] {
        get { UserDefaults.standard.data(forKey: "healthWritten").flatMap { try? JSONDecoder().decode([String: WrittenMeal].self, from: $0) } ?? [:] }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "healthWritten") }
    }

    /// One run at a time, each reading the diary when its turn comes.
    private func writeMeals() async {
        let earlier = writing
        let task = Task {
            await earlier?.value
            await writeNow()
        }
        writing = task
        await task.value
    }

    private func writeNow() async {
        // The demo's meals are never written, and its diary says nothing about meals written from the person's own.
        guard available, counts || !written.isEmpty, let diary = diary?(), diary.real, mayWriteFood else { return }
        if counts && countsFrom == nil {
            let since = UserDefaults.standard.object(forKey: "healthCountsSince") as? Date ?? Date()
            guard let others = await daily(.dietaryEnergyConsumed, .kilocalorie(), .cumulativeSum,
                                           from: Calendar.current.startOfDay(for: since)) else { return }
            keep(countsFrom: firstFreeDay(since: since, now: Date(), taken: Set(others.keys)))
        }
        let plan = mealWrites(diary.snapshot.entries, written: written, from: counts ? countsFrom : nil)
        do {
            for id in plan.delete {
                try await delete(meal: id)
                written[id] = nil
            }
            for (id, meal) in plan.save {
                try await delete(meal: id)
                // Holds its place while nothing is in Apple Health, so that a failed save is tried again.
                if written[id] != nil { written[id] = WrittenMeal(time: meal.time, values: [:]) }
                try await health.save(samples(id, meal))
                written[id] = meal
            }
        } catch let error as HKError where error.code == .errorDatabaseInaccessible {
            // Locked: the next run does it.
        } catch {
            problem = "A meal could not be saved to Apple Health: \(error.localizedDescription)"
        }
    }

    /// Adapted from Health Nutrition (Apache-2.0): a sync identifier per meal and nutrient, so that Apple
    /// Health never holds one twice, and deletion limited to this app's own samples.
    private func samples(_ id: String, _ meal: WrittenMeal) -> [HKQuantitySample] {
        let version = Int(Date().timeIntervalSince1970)
        return Health.nutrients.compactMap { nutrient in
            guard let value = meal.values[nutrient.part.rawValue], value > 0 else { return nil }
            return HKQuantitySample(
                type: HKQuantityType(nutrient.id), quantity: HKQuantity(unit: nutrient.unit, doubleValue: value),
                start: meal.time, end: meal.time,
                metadata: [Health.mealKey: id, HKMetadataKeySyncIdentifier: "healthr.\(id).\(nutrient.part.rawValue)",
                           HKMetadataKeySyncVersion: NSNumber(value: version)])
        }
    }

    private func delete(meal id: String) async throws {
        let own = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: Health.mealKey, allowedValues: [id]),
        ])
        for nutrient in Health.nutrients {
            do {
                _ = try await health.deleteObjects(of: HKQuantityType(nutrient.id), predicate: own)
            } catch let error as HKError where error.code == .errorNoData {}
        }
    }

    fileprivate func types(_ kind: HealthKind) -> [HKSampleType] {
        switch kind {
        case .food: return [HKQuantityType(.dietaryEnergyConsumed), HKQuantityType(.dietaryProtein),
                            HKQuantityType(.dietaryCarbohydrates), HKQuantityType(.dietaryFatTotal)]
        case .sleep: return [HKCategoryType(.sleepAnalysis)]
        case .steps: return [HKQuantityType(.stepCount)]
        case .weight: return [HKQuantityType(.bodyMass)]
        case .workouts: return [HKObjectType.workoutType()]
        }
    }

    /// iOS asks once for each kind. It never says whether reading was refused; a refused kind reads as empty.
    func turnOn(_ kind: HealthKind) async {
        guard available else { problem = "This device has no Apple Health."; return }
        do {
            try await health.requestAuthorization(toShare: [], read: Set(types(kind)))
        } catch {
            problem = "Apple Health could not be asked: \(error.localizedDescription)"
            return
        }
        reads.insert(kind)
        keepReads()
        await refresh()
        observe()
    }

    func turnOff(_ kind: HealthKind) {
        reads.remove(kind)
        keepReads()
        days = HealthDays()
        Task { await refresh() }
        observe()
    }

    /// Wakes the app, when iOS allows, to send what changed. Called at launch and when a kind changes.
    func observe() {
        guard available else { return }
        observers.forEach(health.stop)
        observers = []
        health.disableAllBackgroundDelivery { _, _ in }
        for type in reads.flatMap(types) {
            let query = HKObserverQuery(sampleType: type, predicate: nil) { _, done, error in
                Task { @MainActor in
                    if error == nil {
                        await self.refresh()
                        await self.sync()
                    }
                    done()
                }
            }
            observers.append(query)
            health.execute(query)
            // A build signed without the entitlement refuses this; sending while open still works.
            health.enableBackgroundDelivery(for: type, frequency: .hourly) { _, _ in }
        }
    }

    /// A kind that cannot be read, locked device or refused, is left empty and Home says so.
    /// iOS reports a lock as an error and a refusal as no data.
    func refresh(now: Date = Date()) async {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -29, to: today) ?? today
        var next = HealthDays()
        var failed = false
        if reads.contains(.food) {
            for (part, identifier, unit) in Health.nutrients {
                let found = await daily(identifier, unit, .cumulativeSum, from: start)
                failed = failed || found == nil
                for (day, value) in found ?? [:] {
                    next.food[day, default: Macros()][part] = Int(value.rounded())
                }
            }
        }
        if reads.contains(.steps) {
            let found = await daily(.stepCount, .count(), .cumulativeSum, from: start)
            failed = failed || found == nil
            next.steps = found ?? [:]
        }
        if reads.contains(.weight) {
            // A year back, for weight by month.
            let year = calendar.date(byAdding: .day, value: -366, to: today) ?? today
            let found = await daily(.bodyMass, .gramUnit(with: .kilo), .mostRecent, from: year)
            failed = failed || found == nil
            next.weight = found ?? [:]
        }
        if reads.contains(.sleep) {
            let asleep = HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue)
            let query = HKSampleQueryDescriptor(
                predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis),
                                             predicate: HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-12 * 3600), end: nil))],
                sortDescriptors: [SortDescriptor(\.startDate)])
            let found = try? await query.result(for: health)
            failed = failed || found == nil
            let samples = found ?? []
            (next.sleep, next.asleep) = nights(samples.filter { asleep.contains($0.value) }
                .map { DateInterval(start: $0.startDate, end: $0.endDate) })
        }
        if reads.contains(.workouts) {
            let query = HKSampleQueryDescriptor(
                predicates: [.workout(HKQuery.predicateForSamples(withStart: start, end: nil))],
                sortDescriptors: [SortDescriptor(\.startDate)])
            let found = try? await query.result(for: health)
            failed = failed || found == nil
            next.workouts = (found ?? []).map { workout in
                let distance = [HKQuantityTypeIdentifier.distanceWalkingRunning, .distanceCycling, .distanceSwimming]
                    .compactMap { workout.statistics(for: HKQuantityType($0))?.sumQuantity() }.first
                return Workout(start: workout.startDate, type: Health.name(workout.workoutActivityType),
                               minutes: (workout.duration / 60).rounded(),
                               kcal: workout.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity()?
                                   .doubleValue(for: .kilocalorie()).rounded(),
                               km: distance.map { ($0.doubleValue(for: .meterUnit(with: .kilo)) * 100).rounded() / 100 })
            }
        }
        days = next
        readAll = !failed
    }

    private func daily(_ identifier: HKQuantityTypeIdentifier, _ unit: HKUnit, _ options: HKStatisticsOptions,
                       from start: Date) async -> DayValues? {
        let query = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(identifier), predicate: NSCompoundPredicate(andPredicateWithSubpredicates: [
                HKQuery.predicateForSamples(withStart: start, end: nil),
                // The meals this app wrote are already in its diary.
                NSCompoundPredicate(notPredicateWithSubpredicate: HKQuery.predicateForObjects(withMetadataKey: Health.mealKey)),
            ])),
            options: options, anchorDate: start, intervalComponents: DateComponents(day: 1))
        guard let result = try? await query.result(for: health) else { return nil }
        var values: DayValues = [:]
        for statistics in result.statistics() {
            let quantity = options == .mostRecent ? statistics.mostRecentQuantity() : statistics.sumQuantity()
            if let quantity { values[dayKey(statistics.startDate)] = quantity.doubleValue(for: unit) }
        }
        return values
    }

    private static func name(_ type: HKWorkoutActivityType) -> String {
        switch type {
        case .running: return "Running"
        case .walking: return "Walking"
        case .cycling: return "Cycling"
        case .swimming: return "Swimming"
        case .hiking: return "Hiking"
        case .yoga: return "Yoga"
        case .traditionalStrengthTraining, .functionalStrengthTraining: return "Strength"
        case .highIntensityIntervalTraining: return "Intervals"
        default: return "Other"
        }
    }
    #endif
}

#if DEBUG && targetEnvironment(simulator)
extension Health {
    /// Writes five weeks of invented data into the simulator's Apple Health and turns every kind on,
    /// for the launch argument `-seed-health`. A device build does not hold this.
    func seedSimulator(now: Date = Date()) async throws {
        let all = Set(HealthKind.allCases.flatMap(types))
        try await health.requestAuthorization(toShare: all, read: all)
        let calendar = Calendar.current
        var samples: [HKSample] = []
        for back in 0...35 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now)) else { continue }
            let at = { (hour: Double) in day.addingTimeInterval(hour * 3600) }
            let i = back % 7
            func quantity(_ id: HKQuantityTypeIdentifier, _ unit: HKUnit, _ value: Double, _ time: Date) {
                if time <= now {
                    samples.append(HKQuantitySample(type: HKQuantityType(id), quantity: HKQuantity(unit: unit, doubleValue: value),
                                                    start: time, end: time))
                }
            }
            let protein: [Double] = [92, 108, 74, 115, 101, 88, 69]
            if back > 0 {
                quantity(.dietaryProtein, .gram(), protein[i], at(12))
                quantity(.dietaryEnergyConsumed, .kilocalorie(), 1700 + Double(i) * 80, at(12))
                quantity(.dietaryCarbohydrates, .gram(), 190 + Double(i) * 10, at(12))
                quantity(.dietaryFatTotal, .gram(), 50 + Double(i) * 3, at(12))
            }
            quantity(.stepCount, .count(), [7200, 9400, 6100, 10200, 8800, 11600, 5200][i], at(0.5))
            quantity(.bodyMass, .gramUnit(with: .kilo), 72.3 + Double(back) * 0.04, at(0.25))
            let bed = at([-0.4, -0.8, 0.3, -0.9, -0.6, 0.2, 0.4][i])
            let wake = bed.addingTimeInterval([6.6, 7.1, 6.4, 7.8, 7.2, 6.1, 8.0][i] * 3600)
            if wake <= now {
                samples.append(HKCategorySample(type: HKCategoryType(.sleepAnalysis),
                                                value: HKCategoryValueSleepAnalysis.asleepCore.rawValue, start: bed, end: wake))
            }
        }
        try await health.save(samples)
        for kind in HealthKind.allCases { await turnOn(kind) }
    }
}
#endif
