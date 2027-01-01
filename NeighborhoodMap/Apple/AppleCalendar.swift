import EventKit
import Foundation
import UIKit

/// Keeps neighbors' birthdays in a calendar of their own, called "NeighborhoodMap birthdays".
/// It never touches your other calendars.
actor AppleCalendar: BirthdayCalendar {
    private static let title = "\(Town.name) birthdays"
    private static let link = "neighborhoodmap://person/"
    private static let savedID = "birthdayCalendar"

    private let store = EKEventStore()

    func askAccess() async -> Access {
        if EKEventStore.authorizationStatus(for: .event) != .fullAccess {
            _ = try? await store.requestFullAccessToEvents()
        }
        return EKEventStore.authorizationStatus(for: .event) == .fullAccess ? .yes : .no
    }

    private func calendar() throws -> EKCalendar? {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw AppleProblem.noAccess }
        if let id = UserDefaults.standard.string(forKey: Self.savedID), let saved = store.calendar(withIdentifier: id) {
            return saved
        }
        // iCloud can give a calendar a new identifier, so fall back to its name.
        let named = store.calendars(for: .event).first { $0.title == Self.title && $0.allowsContentModifications }
        if let named { UserDefaults.standard.set(named.calendarIdentifier, forKey: Self.savedID) }
        return named
    }

    func create() async throws {
        if try calendar() != nil { return }
        // Some accounts, such as Google, don't let apps add calendars. Try the usual one, then the rest.
        var sources: [EKSource] = []
        if let usual = store.defaultCalendarForNewEvents?.source { sources.append(usual) }
        sources += store.sources.filter { $0.sourceType == .calDAV && $0.title == "iCloud" }
        sources += store.sources.filter { $0.sourceType == .local }
        sources += store.sources.filter { $0.sourceType == .calDAV }

        var failure: Error = CloudProblem.other("No calendar account on this phone can hold a new calendar.")
        for source in sources {
            let fresh = EKCalendar(for: .event, eventStore: store)
            fresh.title = Self.title
            fresh.cgColor = UIColor(red: 0.12, green: 0.48, blue: 0.30, alpha: 1).cgColor
            fresh.source = source
            do {
                try store.saveCalendar(fresh, commit: true)
                UserDefaults.standard.set(fresh.calendarIdentifier, forKey: Self.savedID)
                return
            } catch {
                failure = error
            }
        }
        throw failure
    }

    /// Each person's next birthday event. The link inside the event says who it is for.
    private func upcoming(in calendar: EKCalendar) -> [String: EKEvent] {
        let today = Calendar.current.startOfDay(for: Date())
        guard let end = Calendar.current.date(byAdding: .day, value: 400, to: today) else { return [:] }
        let search = store.predicateForEvents(withStart: today, end: end, calendars: [calendar])
        var found: [String: EKEvent] = [:]
        for event in store.events(matching: search).sorted(by: { $0.startDate < $1.startDate }) {
            guard let link = event.url?.absoluteString, link.hasPrefix(Self.link) else { continue }
            let person = String(link.dropFirst(Self.link.count))
            if found[person] == nil { found[person] = event }
        }
        return found
    }

    func read() async throws -> [String: BirthdayEvent]? {
        guard let calendar = try calendar() else { return nil }
        return upcoming(in: calendar).mapValues { event in
            let date = Birthday(date: event.startDate, keepYear: false)
            return BirthdayEvent(title: event.title ?? "", day: String(date.text.dropFirst(2)), note: event.notes ?? "")
        }
    }

    func put(_ wanted: BirthdayEvent, for person: String) async throws {
        guard let calendar = try calendar(), let birthday = Birthday("--" + wanted.day),
              let next = birthday.next(from: Date()) else { return }
        let old = upcoming(in: calendar)[person]
        if let old, Calendar.current.isDate(old.startDate, inSameDayAs: next) {
            old.title = wanted.title
            old.notes = wanted.note
            try store.save(old, span: .futureEvents, commit: true)
            return
        }
        let event = EKEvent(eventStore: store)
        event.calendar = calendar
        event.title = wanted.title
        event.notes = wanted.note
        event.url = URL(string: Self.link + person)
        event.isAllDay = true
        event.startDate = next
        event.endDate = next
        event.recurrenceRules = [EKRecurrenceRule(recurrenceWith: .yearly, interval: 1, end: nil)]
        // Keep any alert you set on the old one.
        for alarm in old?.alarms ?? [] { event.addAlarm(EKAlarm(relativeOffset: alarm.relativeOffset)) }
        try store.save(event, span: .futureEvents, commit: true)
        if let old { try store.remove(old, span: .futureEvents, commit: true) }
    }

    func remove(_ person: String) async throws {
        guard let calendar = try calendar(), let event = upcoming(in: calendar)[person] else { return }
        try store.remove(event, span: .futureEvents, commit: true)
    }

    func removeCalendar() async throws {
        if let calendar = try calendar() { try store.removeCalendar(calendar, commit: true) }
        UserDefaults.standard.removeObject(forKey: Self.savedID)
    }
}
