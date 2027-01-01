import Foundation

/// Plain rules with no Apple UI or database code, so they are easy to test.

enum Kind: String, CaseIterable, Codable, Identifiable {
    case adult, child, pet
    var id: String { rawValue }
    var title: String {
        switch self {
        case .adult: return "Adult"
        case .child: return "Kid"
        case .pet: return "Pet"
        }
    }
    var symbol: String {
        switch self {
        case .adult: return "person.fill"
        case .child: return "figure.child"
        case .pet: return "pawprint.fill"
        }
    }
}

enum Names {
    /// "Maya, Tom and Ellie" becomes ["Maya", "Tom", "Ellie"].
    static func split(_ text: String) -> [String] {
        var working = text
        for joiner in [" and ", " And ", " & ", "&", "+", ";", "\n"] {
            working = working.replacingOccurrences(of: joiner, with: ",")
        }
        return working
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .map { $0.lowercased().hasPrefix("and ") ? String($0.dropFirst(4)) : $0 }
            .filter { !$0.isEmpty }
    }

    /// What the map label says for one house.
    static func label(adults: [String], others: [String], address: String?) -> String {
        let people = adults.isEmpty ? others : adults
        switch people.count {
        case 0:
            let trimmed = (address ?? "").trimmingCharacters(in: .whitespaces)
            return trimmed.isEmpty ? "Unnamed house" : trimmed
        case 1: return people[0]
        case 2: return people[0] + " & " + people[1]
        default: return people[0] + ", " + people[1] + " +\(people.count - 2)"
        }
    }
}

/// A day of any year.
struct MonthDay: Equatable {
    var month: Int
    var day: Int
}

/// What is known of a birthday: "2019-04-12", "--04-12" without the year, or "2019" with only the year.
/// It is stored as that text, so it never shifts a day between time zones.
struct Birthday: Equatable {
    var year: Int?
    var date: MonthDay?

    init(year: Int?, month: Int, day: Int) {
        self.year = year
        date = MonthDay(month: month, day: day)
    }

    init(year: Int) { self.year = year }

    init?(_ text: String?) {
        guard let text else { return nil }
        if text.count == 4, let only = Int(text), only > 0 {
            year = only
            return
        }
        let hasYear = !text.hasPrefix("--")
        let parts = (hasYear ? text : String(text.dropFirst(2))).split(separator: "-").compactMap { Int($0) }
        guard parts.count == (hasYear ? 3 : 2) else { return nil }
        let month = parts[parts.count - 2], day = parts[parts.count - 1]
        guard (1...12).contains(month), (1...31).contains(day) else { return nil }
        year = hasYear ? parts[0] : nil
        date = MonthDay(month: month, day: day)
    }

    init(date: Date, keepYear: Bool, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        year = keepYear ? parts.year : nil
        self.date = MonthDay(month: parts.month ?? 1, day: parts.day ?? 1)
    }

    var text: String {
        guard let date else { return year.map(String.init) ?? "" }
        let monthDay = Birthday.pad(date.month) + "-" + Birthday.pad(date.day)
        if let year { return "\(year)-" + monthDay }
        return "--" + monthDay
    }

    private static func pad(_ number: Int) -> String { number < 10 ? "0\(number)" : "\(number)" }

    /// A date for the picker. With no year, a leap year stands in so Feb 29 works.
    func pickerDate(calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: year ?? 2000, month: date?.month ?? 1, day: date?.day ?? 1)) ?? Date()
    }

    /// The next time this birthday comes round, today included. Nil when only the year is known.
    func next(from today: Date, calendar: Calendar = .current) -> Date? {
        guard let date else { return nil }
        let start = calendar.startOfDay(for: today)
        let thisYear = calendar.component(.year, from: start)
        for candidate in [thisYear, thisYear + 1] {
            // In a year with no Feb 29, this lands on Mar 1.
            if let next = calendar.date(from: DateComponents(year: candidate, month: date.month, day: date.day)), next >= start {
                return next
            }
        }
        return nil
    }

    func daysAway(from today: Date, calendar: Calendar = .current) -> Int? {
        guard let next = next(from: today, calendar: calendar) else { return nil }
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: next).day
    }

    func turning(from today: Date, calendar: Calendar = .current) -> Int? {
        guard let year, let next = next(from: today, calendar: calendar) else { return nil }
        let age = calendar.component(.year, from: next) - year
        return age > 0 ? age : nil
    }
}

extension Birthday {
    /// Dates of birth are kept in the everyday Western calendar, whichever one the phone shows.
    static func western(_ zone: TimeZone = .current) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    /// "Newborn", "8 months" or "Age 6", worked out for the given day. Never stored.
    /// Someone born on Feb 29 gets older on Mar 1 in other years.
    /// With only a year, it is the age they turn this year.
    func age(on today: Date, calendar: Calendar = Birthday.western()) -> String? {
        let now = calendar.dateComponents([.year, .month, .day], from: today)
        guard let year, let thisYear = now.year, let thisMonth = now.month, let thisDay = now.day else { return nil }
        guard let date else {
            if year == thisYear { return "Under 1" }
            return year < thisYear ? "Age \(thisYear - year)" : nil
        }
        var months = (thisYear - year) * 12 + thisMonth - date.month
        if thisDay < date.day { months -= 1 }
        // Born later than today, which a wrong clock can cause.
        guard (thisYear, thisMonth, thisDay) >= (year, date.month, date.day) else { return nil }
        switch months {
        case ..<1: return "Newborn"
        case 1: return "1 month"
        case ..<24: return "\(months) months"
        default: return "Age \(months / 12)"
        }
    }
}

/// A birthday while it is being filled in. Each part can be left out, and a month waits for its day.
struct BirthdayDraft: Equatable {
    private(set) var year: Int?
    private(set) var month: Int?
    private(set) var day: Int?

    /// `waiting` is a month chosen earlier that has no day yet.
    init(_ birthday: Birthday?, waiting: Int? = nil) {
        year = birthday?.year
        month = birthday?.date?.month ?? waiting
        day = birthday?.date?.day
    }

    /// What can be saved so far.
    var birthday: Birthday? {
        if let month, let day { return Birthday(year: year, month: month, day: day) }
        return year.map { Birthday(year: $0) }
    }

    var waiting: Int? { day == nil ? month : nil }

    mutating func choose(year: Int?, today: Date) {
        self.year = year
        tidy(today)
    }

    mutating func choose(month: Int?, today: Date) {
        self.month = month
        tidy(today)
    }

    mutating func choose(day: Int?) { self.day = day }

    /// Newest first. Whatever is already chosen is always among the choices.
    func years(today: Date) -> [Int] {
        let now = BirthdayDraft.parts(today)
        return Set(1900...max(now.year, 1900)).union(year.map { [$0] } ?? []).sorted(by: >)
    }

    func months(today: Date) -> [Int] { Set(allowedMonths(today)).union(month.map { [$0] } ?? []).sorted() }

    func days(today: Date) -> [Int] { Set(allowedDays(today)).union(day.map { [$0] } ?? []).sorted() }

    /// Drops a month or day that can't go with the rest, such as Feb 29 in most years.
    private mutating func tidy(_ today: Date) {
        if let month, !allowedMonths(today).contains(month) { self.month = nil }
        if month == nil { day = nil }
        if let day, !allowedDays(today).contains(day) { self.day = nil }
    }

    /// Nobody is born after today.
    private func allowedMonths(_ today: Date) -> ClosedRange<Int> {
        let now = BirthdayDraft.parts(today)
        return 1...(year == now.year ? now.month : 12)
    }

    private func allowedDays(_ today: Date) -> ClosedRange<Int> {
        let now = BirthdayDraft.parts(today)
        guard let month else { return 1...31 }
        if year == now.year, month == now.month { return 1...now.day }
        // With no year, a leap year stands in so Feb 29 can be chosen.
        let calendar = Birthday.western()
        let first = calendar.date(from: DateComponents(year: year ?? 2000, month: month, day: 1)) ?? today
        return 1...(calendar.range(of: .day, in: .month, for: first)?.count ?? 31)
    }

    private static func parts(_ today: Date) -> (year: Int, month: Int, day: Int) {
        let now = Birthday.western().dateComponents([.year, .month, .day], from: today)
        return (now.year ?? 2000, now.month ?? 12, now.day ?? 31)
    }
}

enum Phone {
    /// Keeps only what a phone link can use.
    static func dialable(_ text: String?) -> String? {
        let kept = (text ?? "").filter { $0.isASCII && ($0.isNumber || $0 == "+") }
        return kept.count >= 7 ? kept : nil
    }
}
