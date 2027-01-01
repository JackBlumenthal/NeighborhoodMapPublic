import Foundation
import Observation

// Optional two-way sync with Apple's Contacts and Calendar. Both start switched off,
// and each phone has its own switches.
//
// The rules, in short:
// - Whichever side changed since last time is copied to the other. If both changed, the map wins.
// - An empty box never erases what the other side has.
// - Nothing here ever deletes a contact.

/// The details that Contacts and the map have in common.
struct Card: Codable, Equatable, Sendable {
    var name = ""
    var phone = ""
    var birthday = ""

    subscript(part: Part) -> String {
        get {
            switch part {
            case .name: return name
            case .phone: return phone
            case .birthday: return birthday
            }
        }
        set {
            switch part {
            case .name: name = newValue
            case .phone: phone = newValue
            case .birthday: birthday = newValue
            }
        }
    }
}

enum Part: String, CaseIterable, Codable, Sendable { case name, phone, birthday }

/// A contact as read from the phone. Mobile numbers come first.
struct ContactEntry: Equatable, Sendable {
    var name = ""
    var phones: [String] = []
    var birthday = ""
    var streets: [String] = []
}

struct ContactPage: Sendable {
    var found: [String: ContactEntry] = [:]
    /// True when iOS shows the app only some contacts, so a missing one may still exist.
    var partial = false
}

struct BirthdayEvent: Equatable, Sendable {
    var title = ""
    /// Month and day, such as "04-12".
    var day = ""
    var note = ""
}

enum Access: Sendable { case yes, some, no }

enum AppleProblem: Error, Equatable { case noAccess }

protocol ContactBook: AnyObject, Sendable {
    func askAccess() async -> Access
    func read(_ ids: [String]) async throws -> ContactPage
    func search(name: String, phone: String) async throws -> [(id: String, entry: ContactEntry)]
    func add(_ card: Card, street: String) async throws -> String
    /// Changes only these details and returns the contact as it now reads.
    func change(_ id: String, to parts: [Part: String], replacing oldPhone: String) async throws -> ContactEntry
}

protocol BirthdayCalendar: AnyObject, Sendable {
    func askAccess() async -> Access
    func create() async throws
    /// The app's own events by person, or nil if its calendar is gone.
    func read() async throws -> [String: BirthdayEvent]?
    func put(_ event: BirthdayEvent, for person: String) async throws
    func remove(_ person: String) async throws
    func removeCalendar() async throws
}

/// Decisions with no side effects, so they are easy to test.
enum Merge {
    enum Move: Equatable { case none, toMap(String), out(String) }

    static func same(_ part: Part, _ a: String, _ b: String) -> Bool {
        part == .phone ? phoneKey(a) == phoneKey(b) : trim(a) == trim(b)
    }

    static func usable(_ part: Part, _ text: String) -> Bool {
        switch part {
        case .name: return !trim(text).isEmpty
        case .phone: return Phone.dialable(text) != nil
        // Contacts has no way to hold only a year.
        case .birthday: return Birthday(text)?.date != nil
        }
    }

    /// "+1 (781) 555-0142" and "781-555-0142" are the same number.
    static func phoneKey(_ text: String) -> String {
        let digits = text.filter { $0.isASCII && $0.isNumber }
        return digits.count == 11 && digits.hasPrefix("1") ? String(digits.dropFirst()) : digits
    }

    /// `seen` holds what each side said last time, or nil when the two have only just been matched.
    static func decide(_ part: Part, map: String, out: String, seen: (map: String, out: String)?) -> Move {
        if same(part, map, out) { return .none }
        let mapReady = usable(part, map), outReady = usable(part, out)
        guard let seen else {
            if !mapReady {
                // Two different years are left alone until one is edited.
                if part == .birthday, let a = Birthday(map)?.year, let b = Birthday(out)?.year, a != b { return .none }
                return outReady ? toMap(part, out, over: map) : .none
            }
            if !outReady { return .out(map) }
            if part == .birthday, let a = Birthday(map), let b = Birthday(out), a.date == b.date {
                // Same day, but only one side knows the year.
                if a.year == nil { return .toMap(out) }
                if b.year == nil { return .out(map) }
            }
            // Both already say something. Leave them alone until one is edited.
            return .none
        }
        if mapReady && !same(part, map, seen.map) { return .out(map) }
        if outReady && !same(part, out, seen.out) { return toMap(part, out, over: map) }
        return .none
    }

    /// A birthday that comes without a year keeps the year the map already has.
    private static func toMap(_ part: Part, _ out: String, over map: String) -> Move {
        guard part == .birthday, var fresh = Birthday(out), fresh.year == nil, let year = Birthday(map)?.year else {
            return .toMap(out)
        }
        fresh.year = year
        return same(part, fresh.text, map) ? .none : .toMap(fresh.text)
    }

    /// The number to compare: one that already agrees, else the one used last time, else the first.
    static func phone(in phones: [String], map: String, seen: String) -> String {
        for wanted in [map, seen] where usable(.phone, wanted) {
            if let match = phones.first(where: { same(.phone, $0, wanted) }) { return match }
        }
        return phones.first ?? ""
    }

    /// Someone counts as the same person when the first name matches and so does the phone or the street.
    /// A shared landline or a common name alone is not enough.
    static func samePerson(_ card: Card, street: String, _ entry: ContactEntry) -> Bool {
        guard let mine = firstWord(card.name), mine == firstWord(entry.name) else { return false }
        if usable(.phone, card.phone), entry.phones.contains(where: { same(.phone, $0, card.phone) }) { return true }
        let home = trim(street).lowercased()
        return !home.isEmpty && entry.streets.contains { trim($0).lowercased() == home }
    }

    /// The day an event sits on. Feb 29 uses Mar 1, so it shows up every year.
    static func day(_ date: MonthDay) -> String {
        if date.month == 2 && date.day == 29 { return "03-01" }
        return String(Birthday(year: nil, month: date.month, day: date.day).text.dropFirst(2))
    }

    private static func trim(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func firstWord(_ name: String) -> String? {
        trim(name).split(separator: " ").first.map { $0.lowercased() }
    }
}

@MainActor
@Observable
final class Companion {
    enum Need: String, Identifiable {
        case contacts = "Contacts", calendar = "Calendars"
        var id: String { rawValue }
    }

    private(set) var contactsOn = false
    private(set) var calendarOn = false
    private(set) var links: [String: Link] = [:]
    private(set) var days: [String: Day] = [:]
    /// iOS lets the app see only some contacts.
    private(set) var someContactsOnly = false
    /// What went wrong last time, if anything.
    private(set) var trouble: String?
    var notice: String?
    /// Set when iOS has said no, and only the person can change that in Settings.
    var needsSettings: Need?

    struct Link: Codable, Equatable {
        var contact: String?
        var map: Card?
        var out: Card?
        /// Switched off for this person, or their contact was deleted.
        var off = false
    }

    struct Day: Codable, Equatable {
        var map: String
        var out: String
        var title: String
        /// Switched off for this person, or their event was deleted.
        var off = false
    }

    private struct Saved: Codable {
        var contactsOn = false
        var calendarOn = false
        var links: [String: Link] = [:]
        var days: [String: Day] = [:]
    }

    @ObservationIgnored private let file: URL
    @ObservationIgnored private let store: MapStore
    @ObservationIgnored private let book: ContactBook
    @ObservationIgnored private let calendar: BirthdayCalendar
    @ObservationIgnored private var running = false
    @ObservationIgnored private var again = false
    @ObservationIgnored private var waiting: Task<Void, Never>?

    init(folder: URL, store: MapStore, book: ContactBook, calendar: BirthdayCalendar) {
        file = folder.appendingPathComponent("apple.json")
        self.store = store
        self.book = book
        self.calendar = calendar
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            contactsOn = saved.contactsOn
            calendarOn = saved.calendarOn
            links = saved.links
            days = saved.days
        }
    }

    private func save() {
        do {
            let saved = Saved(contactsOn: contactsOn, calendarOn: calendarOn, links: links, days: days)
            try JSONEncoder().encode(saved).write(to: file, options: .atomic)
        } catch {
            trouble = "The sync settings could not be saved: \(error.localizedDescription)"
        }
    }

    // MARK: Switches

    func setContacts(_ on: Bool) async {
        guard on else {
            contactsOn = false
            trouble = nil
            save()
            // Birthdays that only Contacts was showing may need an event now.
            await run()
            return
        }
        let access = await book.askAccess()
        guard access != .no else {
            needsSettings = .contacts
            return
        }
        someContactsOnly = access == .some
        contactsOn = true
        save()
        await run()
    }

    func setCalendar(_ on: Bool, removing: Bool = false) async {
        guard on else {
            calendarOn = false
            trouble = nil
            if removing {
                days = [:]
                do {
                    try await calendar.removeCalendar()
                } catch {
                    notice = "The calendar could not be removed: \(error.localizedDescription)"
                }
            }
            save()
            return
        }
        guard await calendar.askAccess() == .yes else {
            needsSettings = .calendar
            return
        }
        do {
            if try await calendar.read() == nil {
                try await calendar.create()
                days = [:]
            }
            calendarOn = true
            save()
            await run()
        } catch {
            notice = "The birthday calendar could not be made: \(error.localizedDescription)"
        }
    }

    /// Turns both switches off and forgets every link. No contact is touched.
    /// Says whether the birthday calendar could be removed, if that was asked for.
    func forget(removingCalendar: Bool) async -> Bool {
        waiting?.cancel()
        contactsOn = false
        calendarOn = false
        while running { try? await Task.sleep(nanoseconds: 100_000_000) }
        links = [:]
        days = [:]
        trouble = nil
        someContactsOnly = false
        try? FileManager.default.removeItem(at: file)
        guard removingCalendar else { return true }
        do {
            try await calendar.removeCalendar()
            return true
        } catch {
            return false
        }
    }

    // MARK: One person at a time

    func isLinked(_ person: String) -> Bool { links[person]?.contact != nil && links[person]?.off == false }

    /// Birthdays that Apple's own Birthdays calendar already shows, because they are in Contacts.
    func isShownByContacts(_ person: String) -> Bool {
        contactsOn && isLinked(person) && Merge.usable(.birthday, links[person]?.out?.birthday ?? "")
    }

    func keepInContacts(_ person: String, _ on: Bool) {
        if on {
            links[person] = Link()
        } else {
            links[person, default: Link()].off = true
        }
        save()
        soon(after: 0.3)
    }

    func keepInCalendar(_ person: String, _ on: Bool) {
        if on {
            days[person] = nil
        } else {
            days[person, default: Day(map: "", out: "", title: "")].off = true
        }
        save()
        soon(after: 0.3)
    }

    /// Ties someone on the map to a contact you picked.
    func link(_ person: String, to contact: String) {
        guard isFree(contact, for: person) else { return }
        links[person] = Link(contact: contact)
        save()
        soon(after: 0.3)
    }

    /// Adds someone to a house from a contact you picked. With the switch off, it is copied once.
    func add(_ contact: String, _ entry: ContactEntry, to house: String) {
        if contactsOn, !isFree(contact, for: nil) { return }
        guard Merge.usable(.name, entry.name) else {
            notice = "That contact has no name."
            return
        }
        let card = Card(name: entry.name, phone: entry.phones.first ?? "", birthday: entry.birthday)
        let id = store.addPerson(card, kind: .adult, to: house)
        if contactsOn {
            links[id] = Link(contact: contact, map: card, out: card)
            save()
        }
    }

    private func isFree(_ contact: String, for person: String?) -> Bool {
        let taken = links.first { $0.key != person && $0.value.contact == contact && !$0.value.off }
        guard let taken, let name = store.person(taken.key)?.name else { return true }
        notice = "That contact already goes with \(name) on the map."
        return false
    }

    // MARK: Running

    /// Waits for a pause, so a half-typed number isn't copied.
    func soon(after seconds: Double = 2.5) {
        guard contactsOn || calendarOn else { return }
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { await self?.run() }
        }
    }

    /// Only one runs at a time. A call during a run makes it go round once more.
    func run() async {
        guard contactsOn || calendarOn else { return }
        again = true
        guard !running else { return }
        running = true
        defer { running = false }
        var rounds = 0
        while again && rounds < 4 {
            again = false
            rounds += 1
            trouble = nil
            do {
                if contactsOn { try await matchContacts() }
                if calendarOn { try await matchCalendar() }
            } catch AppleProblem.noAccess {
                trouble = "\(Town.name) no longer has permission. Turn the switch off and on again."
            } catch {
                trouble = error.localizedDescription
            }
            save()
        }
    }

    private struct Neighbor {
        var person: Person
        var address: String
        var card: Card
    }

    private func neighbors() -> [String: Neighbor] {
        var all: [String: Neighbor] = [:]
        for house in store.houses {
            for person in house.people {
                let card = Card(name: person.name, phone: person.phone, birthday: person.birthday?.text ?? "")
                all[person.id] = Neighbor(person: person, address: house.address, card: card)
            }
        }
        return all
    }

    /// Someone missing from the map is only treated as removed once the map is known to be complete.
    private var mapIsComplete: Bool { store.status == .upToDate }

    // MARK: Contacts

    private func matchContacts() async throws {
        let asked = links.filter { !$0.value.off }.compactMapValues { $0.contact }
        let page = try await book.read(Array(Set(asked.values)))
        someContactsOnly = page.partial

        // From here to the first write there is no waiting, so the map can't change underneath.
        let people = neighbors()
        if mapIsComplete { links = links.filter { people[$0.key] != nil } }
        var writes: [(person: String, contact: String, parts: [Part: String], oldPhone: String)] = []
        var newcomers: [String] = []

        for (id, neighbor) in people where neighbor.person.kind != .pet {
            guard var link = links[id], let contact = link.contact else {
                if links[id]?.off != true, Merge.usable(.phone, neighbor.card.phone),
                   Merge.usable(.name, neighbor.card.name) { newcomers.append(id) }
                continue
            }
            guard !link.off, asked[id] == contact else { continue }
            guard let entry = page.found[contact] else {
                // The contact was deleted. Keep the person on the map and don't make the contact again.
                if !page.partial { links[id] = Link(off: true) }
                continue
            }
            let map = neighbor.card
            let phone = Merge.phone(in: entry.phones, map: map.phone, seen: link.out?.phone ?? "")
            let out = Card(name: entry.name, phone: phone, birthday: entry.birthday)
            var nextMap = map, nextOut = out
            var parts: [Part: String] = [:]
            for part in Part.allCases {
                var seen: (map: String, out: String)?
                if let oldMap = link.map, let oldOut = link.out { seen = (oldMap[part], oldOut[part]) }
                switch Merge.decide(part, map: map[part], out: out[part], seen: seen) {
                case .none: continue
                case .toMap(let text):
                    store.set(id, part.field, .text(text))
                    nextMap[part] = text
                case .out(let text):
                    parts[part] = text
                    // Until the write succeeds, remember the old value so it is tried again.
                    nextMap[part] = seen?.map ?? ""
                }
            }
            link.map = nextMap
            link.out = nextOut
            links[id] = link
            if !parts.isEmpty { writes.append((id, contact, parts, out.phone)) }
        }
        save()

        var failure: Error?
        for write in writes {
            do {
                let entry = try await book.change(write.contact, to: write.parts, replacing: write.oldPhone)
                guard links[write.person]?.contact == write.contact else { continue }
                for (part, text) in write.parts {
                    links[write.person]?.map?[part] = text
                    switch part {
                    case .name: links[write.person]?.out?.name = entry.name
                    case .phone: links[write.person]?.out?.phone = text
                    case .birthday: links[write.person]?.out?.birthday = entry.birthday
                    }
                }
            } catch {
                failure = error
            }
        }
        for id in newcomers {
            do {
                try await welcome(id)
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }

    /// Finds someone's existing contact, or makes one.
    private func welcome(_ id: String) async throws {
        guard let neighbor = neighbors()[id] else { return }
        let card = neighbor.card
        let candidates = try await book.search(name: card.name, phone: card.phone)
        let taken = Set(links.values.filter { !$0.off }.compactMap { $0.contact })
        let match = candidates.first {
            !taken.contains($0.id) && Merge.samePerson(card, street: neighbor.address, $0.entry)
        }
        guard links[id]?.off != true, links[id]?.contact == nil, contactsOn else { return }
        if let match {
            links[id] = Link(contact: match.id)
            again = true
        } else {
            let made = try await book.add(card, street: neighbor.address)
            links[id] = Link(contact: made, map: card, out: card)
        }
        save()
    }

    // MARK: Calendar

    private func matchCalendar() async throws {
        guard let events = try await calendar.read() else {
            calendarOn = false
            days = [:]
            notice = "The \(Town.name) birthdays calendar was deleted, so birthday sync is now off."
            return
        }
        let people = neighbors()
        if mapIsComplete { days = days.filter { people[$0.key] != nil } }
        var writes: [(person: String, event: BirthdayEvent)] = []
        var removals: [String] = []

        for id in events.keys where people[id] == nil && mapIsComplete { removals.append(id) }
        for (id, neighbor) in people {
            let event = events[id]
            let known = days[id]
            guard let birthday = neighbor.person.birthday, let date = birthday.date, known?.off != true, !isShownByContacts(id) else {
                if event != nil { removals.append(id) }
                if known?.off != true { days[id] = nil }
                continue
            }
            let name = neighbor.card.name.trimmingCharacters(in: .whitespaces)
            var wanted = BirthdayEvent(title: (name.isEmpty ? "A neighbor" : name) + "'s birthday",
                                       day: Merge.day(date), note: neighbor.address)
            guard let event else {
                if known != nil {
                    // The event was deleted. Keep the birthday on the map and don't add the event again.
                    days[id]?.off = true
                } else {
                    writes.append((id, wanted))
                }
                continue
            }
            let mapMoved = known == nil || known?.map != wanted.day
            if let known, !mapMoved, event.day != known.out, let moved = Birthday("--" + event.day)?.date {
                let fresh = Birthday(year: birthday.year, month: moved.month, day: moved.day)
                store.set(id, .birthday, .text(fresh.text))
                wanted.day = event.day
                days[id] = Day(map: event.day, out: event.day, title: known.title)
            }
            if event.day != wanted.day && mapMoved || (days[id]?.title ?? event.title) != wanted.title {
                writes.append((id, wanted))
            } else if known == nil {
                days[id] = Day(map: wanted.day, out: event.day, title: wanted.title)
            }
        }
        save()

        var failure: Error?
        for id in removals {
            do { try await calendar.remove(id) } catch { failure = error }
        }
        for write in writes {
            do {
                try await calendar.put(write.event, for: write.person)
                if days[write.person]?.off != true {
                    days[write.person] = Day(map: write.event.day, out: write.event.day, title: write.event.title)
                }
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
    }
}

private extension Part {
    var field: Field {
        switch self {
        case .name: return .name
        case .phone: return .phone
        case .birthday: return .birthday
        }
    }
}
