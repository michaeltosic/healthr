import Foundation

/// A reminder before one meal on one day, worked out on the device from the diary and the goal.
struct Reminder: Equatable, Identifiable {
    /// The day and the meal, such as "2027-01-05 lunch". "Not now" is kept under it.
    var id: String
    var meal: String
    var mealTime: Date
    var body: String

    static let leadMinutes = 20
    var fire: Date { mealTime.addingTimeInterval(TimeInterval(-Self.leadMinutes * 60)) }

    func title(at now: Date) -> String {
        now < mealTime ? "\(meal.capitalized) in about \(Self.leadMinutes) minutes" : "Time for \(meal)"
    }
}

extension Snapshot {
    /// Reminders that are not over, soonest first. One whose time has passed stays for 90 minutes.
    func reminders(now: Date, notNow: Set<String>, limit: Int = 8, calendar: Calendar = .current) -> [Reminder] {
        let times = usualMealTimes(now: now, calendar: calendar)
        let usual = usualMeals
        func minute(_ date: Date) -> Int {
            calendar.component(.hour, from: date) * 60 + calendar.component(.minute, from: date)
        }
        var found: [Reminder] = []
        // An agent's advice goes on the first reminder for its meal.
        var advice = advice(at: now)
        // A week reaches the limit even with one meal a day.
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)) else { break }
            let logged = meals(on: day, calendar: calendar).map { minute($0.time) }
            let open = times.filter { time in
                if offset == 0 && time + 90 <= minute(now) { return false }
                // A logged meal covers every usual time up to 90 minutes after it, and the nearest one
                // within three hours, so that an early lunch is still lunch.
                return !logged.contains { eaten in
                    time <= eaten + 90
                        || (time - eaten <= 180 && time == times.min { abs($0 - eaten) < abs($1 - eaten) })
                }
            }
            let goal = goal(on: day, calendar: calendar).map { Macros(values: $0.values) }
            let target = goal.map { Advice.target(goal: $0, eaten: eaten(on: day, calendar: calendar), meals: open.count) }
            var body = "Set a goal to see what this meal should carry."
            if let goal, let target {
                if target.kcal == 0 { body = "Today’s energy is used up." }
                else if target.protein == 0 { body = "Aim for about \(Macro.kcal.text(target.kcal))." }
                else { body = "Aim for about \(Macro.protein.text(target.protein)) of protein and \(Macro.kcal.text(target.kcal))." }
                if target.kcal > 0, let fit = usual.first(where: { Advice.fits($0.plate, target: target, goal: goal) }) {
                    body += " Your usual \(fit.plate.title) fits."
                }
            }
            let missing = meals(on: day, calendar: calendar).uncounted
            if missing > 0 { body += " \(uncountedNote(missing)) today." }
            let date = calendar.dateComponents([.year, .month, .day], from: day)
            for time in open {
                let meal = time < 11 * 60 ? "breakfast" : time < 15 * 60 ? "lunch" : time < 17 * 60 + 30 ? "snack" : "dinner"
                let id = String(format: "%04d-%02d-%02d %@", date.year ?? 0, date.month ?? 0, date.day ?? 0, meal)
                // Two usual times can share a name; one reminder a name and day.
                guard !notNow.contains(id), !found.contains(where: { $0.id == id }),
                      let at = calendar.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: day) else { continue }
                var said = body
                if let card = advice, let meant = card.mealTime, let by = card.by, let text = card.result,
                   abs(at.timeIntervalSince(meant)) <= 90 * 60 {
                    said += "\n\(by): \(text)"
                    advice = nil
                }
                found.append(Reminder(id: id, meal: meal, mealTime: at, body: said))
                if found.count == limit { return found }
            }
        }
        return found
    }
}
