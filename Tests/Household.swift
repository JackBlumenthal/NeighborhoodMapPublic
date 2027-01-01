// Checks that households never put anyone's map at risk. Run from the project folder:
//   swiftc -swift-version 5 -parse-as-library -module-name NeighborhoodMap NeighborhoodMap/Core/*.swift Tests/Household.swift -o /tmp/household && /tmp/household
// Give it folders holding a map.json from an older version to check that those load too.
import Foundation

/// A pretend iCloud map that keeps the latest value of every field.
final class PretendServer: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [String: [String: Wire]] = [:]
    private var order: [String: Int] = [:]
    private var count = 0
    var gone = false
    /// What this server answers with instead of working.
    var trouble: CloudProblem?

    func push(_ changes: [Change]) throws {
        try lock.withLock {
            if let trouble { throw trouble }
            if gone { throw CloudProblem.noMap }
            for change in changes {
                count += 1
                items[change.id, default: [:]].merge(change.fields) { $1 }
                order[change.id] = count
            }
        }
    }

    func pull(_ token: Data?) throws -> Page {
        try lock.withLock {
            if let trouble { throw trouble }
            if gone { throw CloudProblem.noMap }
            let seen = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
            let new = order.filter { $0.value > seen }.sorted { $0.value < $1.value }
            return Page(changes: new.map { Change(id: $0.key, fields: items[$0.key] ?? [:]) },
                        token: Data(String(count).utf8), more: false)
        }
    }

    func delete() throws {
        try lock.withLock {
            if let trouble { throw trouble }
            items = [:]
            order = [:]
            gone = true
        }
    }

    var isEmpty: Bool { lock.withLock { items.isEmpty } }
    var fieldNames: Set<String> { lock.withLock { Set(items.values.flatMap { $0.keys }) } }
}

final class PretendCloud: Cloud, @unchecked Sendable {
    let server: PretendServer
    init(_ server: PretendServer) { self.server = server }
    func prepare() async throws {
        if let trouble = server.trouble { throw trouble }
        server.gone = false
    }
    func leave() async throws { if let trouble = server.trouble { throw trouble } }
    func deleteMap() async throws { try server.delete() }
    func push(_ changes: [Change]) async throws { try server.push(changes) }
    func pull(since token: Data?) async throws -> Page { try server.pull(token) }
}

@MainActor
@main
enum HouseholdChecks {
    static var failures = 0

    static func check(_ good: Bool, _ what: String) {
        print(good ? "ok    \(what)" : "FAIL  \(what)")
        if !good { failures += 1 }
    }

    static func folder() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("household-" + UUID().uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func phone(_ folder: URL, own: PretendServer, shared: PretendServer, server: String = "live") -> MapStore {
        MapStore(folder: folder, server: server) { $0 == .mine ? PretendCloud(own) : PretendCloud(shared) }
    }

    static func main() async throws {
        try await oldMaps()
        try await syncing()
        try await addresses()
        try await joiningAndLeaving()
        try await newPhones()
        try await whoIsNew()
        try await editingTogether()
        try await endings()
        try backups()
        ages()
        years()
        contactYears()
        try await kids()
        try await deleting()
        try await forgetting()
        try await onlyYears()
        print(failures == 0 ? "All good" : "\(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }

    static func oldMaps() async throws {
        let empty = phone(folder(), own: PretendServer(), shared: PretendServer())
        check(!empty.hasHousehold, "a new phone sees the welcome page")

        // A map with houses, but nothing about a household.
        let place = folder()
        let before = phone(place, own: PretendServer(), shared: PretendServer(), server: "test")
        let id = before.addHouse(latitude: 1, longitude: 2, address: "1 Test St", names: "Ann and Bob")
        before.addStory("Lent a ladder", to: id)
        before.saveNow()
        let after = phone(place, own: PretendServer(), shared: PretendServer())
        check(after.houses.count == 1 && after.houses.first?.people.count == 2 && after.houses.first?.stories.count == 1,
              "a map without a household keeps everything")
        check(after.hasHousehold && after.household == nil && after.householdName == "Our household",
              "it opens on the home page as Our household")
        await after.sync()
        check(after.houses.count == 1 && after.status == .upToDate, "it is still there after moving to the live iCloud")

        for path in CommandLine.arguments.dropFirst() {
            let copy = folder()
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
            let old = phone(copy, own: PretendServer(), shared: PretendServer())
            await old.sync()
            check(old.notice == nil && old.hasHousehold && old.houses.count == 3
                  && old.houses.flatMap(\.people).count == 4 && old.houses.flatMap(\.stories).count == 1,
                  "a map from \(URL(fileURLWithPath: path).lastPathComponent) loads whole")
        }
    }

    static func syncing() async throws {
        let own = PretendServer()
        let one = phone(folder(), own: own, shared: PretendServer())
        let two = phone(folder(), own: own, shared: PretendServer())
        one.nameHousehold("  The Garcias ")
        one.placeHousehold(latitude: 42, longitude: -71, address: "1 Main St")
        await one.sync()
        await two.sync()
        check(two.household == Household(name: "The Garcias", address: "1 Main St", latitude: 42, longitude: -71), "the household reaches the other phone")
        two.nameHousehold("Garcia and Lee")
        await two.sync()
        await one.sync()
        check(one.householdName == "Garcia and Lee", "a new name comes back")
        check(one.houses.isEmpty && two.houses.isEmpty, "the household is never a house")
        check(one.hasHousehold && two.hasHousehold, "a named household without houses skips the welcome page")
        check(own.fieldNames.isSubset(of: Set(Field.allCases.map(\.rawValue))), "only known fields are sent")
        let allowed: Set<String> = ["type", "house", "gone", "created", "address", "latitude", "longitude", "color",
                                    "name", "kind", "phone", "birthday", "note", "text", "image", "thumbnail"]
        check(Set(Field.allCases.map(\.rawValue)) == allowed, "the fields are the ones deployed to iCloud")
    }

    static func addresses() async throws {
        let shared = PretendServer()
        let head = phone(folder(), own: shared, shared: PretendServer())
        let id = head.addHouse(latitude: 1, longitude: 2, address: "1 Test St", names: "Ann and Bob")
        head.addStory("Lent a ladder", to: id)
        head.addHouse(latitude: 42, longitude: -71, names: "Next door")
        head.nameHousehold("The Garcias")
        await head.sync()
        let place = folder()
        let partner = phone(place, own: PretendServer(), shared: shared)
        partner.join(zone: "NeighborhoodMap", owner: "head")
        await partner.sync()

        let before = head.houses
        head.placeHousehold(latitude: 42, longitude: -71, address: "1 Main St")
        check(head.houses == before, "setting the address changes no house")
        await head.sync()
        await partner.sync()
        check(partner.household == Household(name: "The Garcias", address: "1 Main St", latitude: 42, longitude: -71),
              "the address reaches the partner")
        partner.placeHousehold(latitude: 43, longitude: -72, address: "2 New St")
        partner.saveNow()
        let reopened = phone(place, own: PretendServer(), shared: shared)
        check(reopened.household?.address == "2 New St", "a new address survives closing the app before it is sent")
        await reopened.sync()
        await head.sync()
        check(head.household == Household(name: "The Garcias", address: "2 New St", latitude: 43, longitude: -72),
              "the partner can change it too")
        check(head.houses == before && reopened.houses == before, "and every house is still exactly where it was")
    }

    static func joiningAndLeaving() async throws {
        let shared = PretendServer()
        let head = phone(folder(), own: shared, shared: PretendServer())
        head.nameHousehold("Head's name")
        head.placeHousehold(latitude: 10, longitude: 20, address: "Head's house")
        head.addHouse(latitude: 1, longitude: 1, names: "From head")
        await head.sync()

        let place = folder()
        let own = PretendServer()
        let partner = phone(place, own: own, shared: shared)
        partner.nameHousehold("Partner's name")
        partner.placeHousehold(latitude: 50, longitude: 60, address: "Partner's house")
        let brought = partner.addHouse(latitude: 2, longitude: 2, names: "From partner")
        partner.addPhoto(Data([1, 2, 3]), thumbnail: Data([4, 5]), to: brought)
        await partner.sync()
        partner.join(zone: "NeighborhoodMap", owner: "head")
        await partner.sync()
        await head.sync()
        check(partner.houses.count == 2 && head.houses.count == 2, "joining keeps the houses from both phones")
        check(head.houses.first { $0.id == brought }?.photos.count == 1, "photos come along")
        check(partner.household == head.household && head.householdName == "Head's name",
              "the head's household name and house win")

        shared.gone = true
        await partner.sync()
        check(partner.status == .stopped && partner.houses.count == 2, "losing the shared map keeps a copy")
        partner.saveNow()
        let again = phone(place, own: own, shared: shared)
        await again.sync()
        check(again.status == .stopped && again.houses.count == 2, "and it is still there after reopening the app")
        again.keepOwnCopy()
        await again.sync()
        check(again.home == .mine && again.status == .upToDate && again.houses.count == 2
              && again.houses.flatMap(\.photos).count == 1, "keeping the copy keeps everything")
        check(again.household == head.household, "the copy keeps its household details")
        let fresh = phone(folder(), own: own, shared: PretendServer())
        await fresh.sync()
        check(fresh.houses.count == 2, "the copy is safe in the partner's own iCloud")

        let other = phone(folder(), own: PretendServer(), shared: shared)
        shared.gone = false
        other.join(zone: "NeighborhoodMap", owner: "head")
        await other.sync()
        shared.gone = true
        await other.sync()
        other.startOver()
        await other.sync()
        check(other.houses.isEmpty && !other.hasHousehold, "starting over goes back to the welcome page")
        shared.gone = false
        await head.sync()
        check(head.houses.count == 2, "and leaves the head's map alone")
    }

    /// A phone that hasn't heard from iCloud yet must not write over what is there.
    static func newPhones() async throws {
        for trouble in [CloudProblem.offline, .signedOut, .busy(seconds: 1)] {
            let own = PretendServer()
            let first = phone(folder(), own: own, shared: PretendServer())
            first.nameHousehold("The Garcias")
            first.placeHousehold(latitude: 42, longitude: -71, address: "1 Main St")
            let kept = first.addHouse(latitude: 1, longitude: 2, names: "Ann")
            await first.sync()

            own.trouble = trouble
            let place = folder()
            let second = phone(place, own: own, shared: PretendServer())
            await second.sync()
            second.nameHousehold("Typed too early")
            second.placeHousehold(latitude: 5, longitude: 6, address: "Wrong St")
            second.addOurHouse(latitude: 5, longitude: 6, address: "Wrong St", name: "Sam")
            check(second.houses.count == 1, "the new map can be used straight away")
            second.saveNow()
            own.trouble = nil
            let reopened = phone(place, own: own, shared: PretendServer())
            await reopened.sync()
            await first.sync()
            let right = Household(name: "The Garcias", address: "1 Main St", latitude: 42, longitude: -71)
            check(first.household == right && reopened.household == right,
                  "setting up while iCloud is \(trouble) doesn't replace the household already there")
            check(reopened.houses.map(\.id) == [kept] && first.houses.map(\.id) == [kept],
                  "its houses arrive, and the one from setting up isn't added twice")
        }

        // Someone who had already written on the new house keeps it.
        let busy = PretendServer()
        let old = phone(folder(), own: busy, shared: PretendServer())
        old.addHouse(latitude: 1, longitude: 2, names: "Ann")
        await old.sync()
        let eager = phone(folder(), own: busy, shared: PretendServer())
        eager.addStory("Moved in today", to: eager.addOurHouse(latitude: 5, longitude: 6, address: "", name: "Sam"))
        await eager.sync()
        await old.sync()
        check(eager.houses.count == 2 && old.houses.count == 2, "a first house with something written on it is kept")

        // Nothing in iCloud: what was typed offline is sent once there is a connection.
        let own = PretendServer()
        own.trouble = .offline
        let alone = phone(folder(), own: own, shared: PretendServer())
        await alone.sync()
        alone.nameHousehold("Garcia")
        alone.placeHousehold(latitude: 5, longitude: 6, address: "5 New St")
        alone.addOurHouse(latitude: 5, longitude: 6, address: "5 New St", name: "Sam")
        own.trouble = nil
        await alone.sync()
        let other = phone(folder(), own: own, shared: PretendServer())
        await other.sync()
        check(other.household == Household(name: "Garcia", address: "5 New St", latitude: 5, longitude: 6),
              "a household started offline is sent later")
        check(alone.houses.count == 1 && other.houses.count == 1 && other.houses.first?.color == 2, "with its first house")

        // iCloud has a household without an address, and this phone typed one.
        let bare = PretendServer()
        let named = phone(folder(), own: bare, shared: PretendServer())
        named.nameHousehold("The Garcias")
        await named.sync()
        let late = phone(folder(), own: bare, shared: PretendServer())
        late.nameHousehold("Something else")
        late.placeHousehold(latitude: 5, longitude: 6, address: "5 New St")
        await late.sync()
        await named.sync()
        check(named.household == Household(name: "The Garcias", address: "5 New St", latitude: 5, longitude: 6)
              && late.household == named.household, "an address missing from iCloud is filled in on both phones")

        // A phone that knows its map keeps an edit made offline.
        bare.trouble = .offline
        named.nameHousehold("Garcia and Lee")
        named.saveNow()
        bare.trouble = .expired
        await named.sync()
        bare.trouble = nil
        named.nameHousehold("Garcia-Lee")
        await named.sync()
        await late.sync()
        check(late.householdName == "Garcia-Lee", "a known phone's own edit is never dropped")
    }

    static func whoIsNew() async throws {
        let place = folder()
        let own = PretendServer()
        let one = phone(place, own: own, shared: PretendServer())
        let id = one.addHouse(latitude: 1, longitude: 2, names: "Ann")
        await one.sync()
        one.remove(id)
        check(one.houses.isEmpty && one.hasHousehold, "deleting the last house doesn't go back to the welcome page")
        await one.sync()
        one.saveNow()
        check(phone(place, own: own, shared: PretendServer()).hasHousehold, "nor after reopening the app")

        check(JoinQuestion(from: "Kim", homes: 0, hasHousehold: false, alreadyOn: false) == nil, "a new phone joins straight away")
        check(JoinQuestion(from: "Kim", homes: 3, hasHousehold: true, alreadyOn: true) == nil, "so does one already on that map")
        let ask = JoinQuestion(from: "Kim", homes: 3, hasHousehold: true, alreadyOn: false)
        check(ask?.title == "Join Kim's household?" && ask?.button == "Join and add my 3 homes"
              && ask?.message.contains("3 homes") == true && ask?.message.contains("two people") == true,
              "anyone else is asked first, and told what is added")
        check(JoinQuestion(from: "", homes: 0, hasHousehold: true, alreadyOn: false)?.button == "Join", "also without houses or a name")
    }

    static func editingTogether() async throws {
        let shared = PretendServer()
        let head = phone(folder(), own: shared, shared: PretendServer())
        head.nameHousehold("The Garcias")
        head.placeHousehold(latitude: 42, longitude: -71, address: "A")
        await head.sync()
        let partner = phone(folder(), own: PretendServer(), shared: shared)
        partner.join(zone: "NeighborhoodMap", owner: "head")
        await partner.sync()

        // Each new place shares one coordinate with the old one.
        head.placeHousehold(latitude: 43, longitude: -71, address: "B")
        partner.placeHousehold(latitude: 42, longitude: -72, address: "C")
        await head.sync()
        await partner.sync()
        await head.sync()
        check(head.household == partner.household, "both phones end up with the same household")
        check(head.household == Household(name: "The Garcias", address: "C", latitude: 42, longitude: -72),
              "an address never ends up with the other one's place")

        partner.nameHousehold("Garcia and Lee")
        head.placeHousehold(latitude: 44, longitude: -73, address: "D")
        await partner.sync()
        await head.sync()
        await partner.sync()
        check(partner.household == Household(name: "Garcia and Lee", address: "D", latitude: 44, longitude: -73)
              && head.household == partner.household, "a name and an address changed at once both survive")
    }

    static func endings() async throws {
        let shared = PretendServer()
        let head = phone(folder(), own: shared, shared: PretendServer())
        head.addHouse(latitude: 1, longitude: 1, names: "Ann")
        await head.sync()
        let place = folder()
        let partner = phone(place, own: PretendServer(), shared: shared)
        partner.join(zone: "NeighborhoodMap", owner: "head")
        await partner.sync()
        shared.gone = true
        await partner.sync()
        shared.trouble = .offline
        await partner.sync()
        check(partner.status == .stopped, "losing the connection doesn't bring an ended household back")
        partner.saveNow()
        let reopened = phone(place, own: PretendServer(), shared: shared)
        check(reopened.status == .stopped, "nor does reopening the app")
        shared.trouble = nil
        shared.gone = false
        reopened.join(zone: "NeighborhoodMap", owner: "head")
        await reopened.sync()
        check(reopened.status == .upToDate && reopened.houses.count == 1, "a new invitation to the same map works")

        reopened.sharingEnded()
        await reopened.sync()
        check(reopened.status == .stopped && reopened.houses.count == 1,
              "after leaving, a slow answer from iCloud doesn't undo it")
    }

    static func backups() throws {
        let one = phone(folder(), own: PretendServer(), shared: PretendServer())
        one.nameHousehold("The Garcias")
        one.placeHousehold(latitude: 42, longitude: -71, address: "1 Main St")
        let id = one.addHouse(latitude: 1, longitude: 2, address: "1 Test St", names: "Ann")
        one.addPhoto(Data([1, 2, 3]), thumbnail: Data([4, 5]), to: id)
        let data = try one.backup()

        let two = phone(folder(), own: PretendServer(), shared: PretendServer())
        check(try two.restore(data) == 1 && two.houses.count == 1 && two.houses.first?.photos.count == 1, "a backup restores its houses")
        check(two.household == one.household, "and the household")
        let named = phone(folder(), own: PretendServer(), shared: PretendServer())
        named.nameHousehold("Ours")
        _ = try named.restore(data)
        check(named.householdName == "Ours" && named.household?.latitude == 42, "without renaming a household that has a name")

        var old = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        check((old["household"] as? [String: Any])?["address"] as? String == "1 Main St", "a backup holds the address")
        old["household"] = nil
        let three = phone(folder(), own: PretendServer(), shared: PretendServer())
        check(try three.restore(JSONSerialization.data(withJSONObject: old)) == 1 && three.household == nil,
              "a backup from an older version still restores")
    }

    static func ages() {
        func age(_ born: String, _ today: String, _ zone: String = "America/New_York", hour: Int = 12) -> String? {
            let calendar = Birthday.western(TimeZone(identifier: zone)!)
            let day = Birthday(today)!
            let date = calendar.date(from: DateComponents(year: day.year, month: day.date?.month, day: day.date?.day, hour: hour))!
            return Birthday(born)!.age(on: date, calendar: calendar)
        }
        check(age("2026-12-27", "2026-12-27") == "Newborn" && age("2026-11-28", "2026-12-27") == "Newborn", "under a month is Newborn")
        check(age("2026-11-27", "2026-12-27") == "1 month" && age("2026-04-20", "2026-12-27") == "8 months"
              && age("2024-12-28", "2026-12-27") == "23 months", "under two years is months")
        check(age("2024-12-27", "2026-12-27") == "Age 2" && age("2020-12-28", "2026-12-27") == "Age 5"
              && age("2020-12-27", "2026-12-27") == "Age 6", "then years, changing on the birthday")
        check(age("2020-02-29", "2027-02-28") == "Age 6" && age("2020-02-29", "2027-03-01") == "Age 7"
              && age("2020-02-29", "2028-02-29") == "Age 8", "Feb 29 turns on Mar 1 in other years")
        check(age("2026-01-31", "2026-02-28") == "Newborn" && age("2026-01-31", "2026-03-01") == "1 month", "short months")
        check(age("2026-12-28", "2026-12-27") == nil, "a date to come has no age")
        for zone in ["Pacific/Kiritimati", "Pacific/Pago_Pago", "Asia/Tokyo"] {
            check(age("2020-12-27", "2026-12-26", zone, hour: 23) == "Age 5" && age("2020-12-27", "2026-12-27", zone, hour: 0) == "Age 6",
                  "changes at midnight in \(zone)")
            let calendar = Birthday.western(TimeZone(identifier: zone)!)
            let kept = Birthday("2020-02-29")!
            check(Birthday(date: kept.pickerDate(calendar: calendar), keepYear: true, calendar: calendar) == kept, "and the picker keeps the day")
        }
    }

    static func years() {
        func day(_ text: String) -> Date { Birthday(text)!.pickerDate(calendar: Birthday.western()).addingTimeInterval(43_200) }
        let today = day("2026-12-31")
        let only = Birthday("2013")
        check(only?.year == 2013 && only?.date == nil && only?.text == "2013", "a year alone is a birthday")
        for text in ["2013", "2013-01-30", "--01-30", "--02-29"] { check(Birthday(text)?.text == text, "\(text) is stored as it was") }
        for text in ["", "13", "abcd", "2013-01", "--13", "-999", "0000", "2013-13-01"] { check(Birthday(text) == nil, "'\(text)' is no birthday") }
        check(only?.age(on: today) == "Age 13" && only?.age(on: day("2027-01-01")) == "Age 14", "a year alone gives the age they turn that year")
        check(Birthday("2026")?.age(on: today) == "Under 1" && Birthday("2025")?.age(on: today) == "Age 1"
              && Birthday("2027")?.age(on: today) == nil, "also for babies and years to come")
        check(Birthday("2013-01-30")?.age(on: today) == "Age 13" && Birthday("--01-30")?.age(on: today) == nil, "an age needs the year")
        check(only?.next(from: today) == nil && only?.daysAway(from: today) == nil && only?.turning(from: today) == nil, "a year alone has no day coming up")

        var draft = BirthdayDraft(nil)
        check(draft.birthday == nil && draft.years(today: today).first == 2026 && draft.years(today: today).last == 1900, "years start with this one")
        draft.choose(year: 2013, today: today)
        check(draft.birthday?.text == "2013" && draft.waiting == nil, "choosing a year is enough")
        draft.choose(month: 1, today: today)
        check(draft.birthday?.text == "2013" && draft.waiting == 1, "a month waits for its day")
        draft = BirthdayDraft(draft.birthday, waiting: draft.waiting)
        draft.choose(day: 30)
        check(draft.birthday?.text == "2013-01-30" && draft.waiting == nil, "and is saved with it")
        draft.choose(year: 2014, today: today)
        check(draft.birthday?.text == "2014-01-30", "a new year keeps the day")
        draft.choose(month: 2, today: today)
        check(draft.birthday?.text == "2014" && draft.waiting == 2 && draft.days(today: today).last == 28, "a day the month doesn't have is dropped")
        draft.choose(month: nil, today: today)
        check(draft.birthday?.text == "2014" && draft.waiting == nil, "taking the month off leaves the year")
        draft.choose(year: nil, today: today)
        check(draft.birthday == nil, "taking the year off leaves nothing")
        draft.choose(month: 2, today: today)
        draft.choose(day: 29)
        check(draft.birthday?.text == "--02-29", "a day without a year still works, Feb 29 too")
        draft.choose(year: 2016, today: today)
        check(draft.birthday?.text == "2016-02-29", "with a leap year")
        draft.choose(year: 2015, today: today)
        check(draft.birthday?.text == "2015" && draft.waiting == 2, "but not with another one")
        var baby = BirthdayDraft(Birthday("--11-05"))
        baby.choose(year: 2026, today: day("2026-03-10"))
        check(baby.birthday?.text == "2026" && baby.months(today: day("2026-03-10")) == [1, 2, 3], "nobody is born after today")
        baby.choose(month: 3, today: day("2026-03-10"))
        check(baby.days(today: day("2026-03-10")) == Array(1...10), "nor later this month")
        check(BirthdayDraft(Birthday("1850-01-01")).years(today: today).last == 1850, "an older year stays among the choices")
    }

    static func contactYears() {
        func decide(_ map: String, _ out: String, _ seen: (map: String, out: String)? = nil) -> Merge.Move {
            Merge.decide(.birthday, map: map, out: out, seen: seen)
        }
        check(decide("2013", "") == .none && decide("2013", "", ("", "")) == .none, "a year alone isn't sent to Contacts")
        check(decide("2013", "--01-30") == .toMap("2013-01-30"), "a contact's day joins the map's year")
        check(decide("2013", "2013-01-30") == .toMap("2013-01-30") && decide("2013", "1980-01-30") == .none, "but another year doesn't replace it")
        check(decide("2013", "2013-01-30", ("2013-01-30", "2013-01-30")) == .none, "taking the day off the map stays that way")
        check(decide("2013-01-30", "--02-01", ("2013-01-30", "--01-30")) == .toMap("2013-02-01"), "a day moved in Contacts keeps the year")
        check(decide("2013-01-30", "--01-30", ("2013-01-30", "2013-01-30")) == .none, "a year removed there stays on the map")
        check(decide("2013-01-30", "", ("2013", "")) == .out("2013-01-30"), "once complete it is sent")
        check(decide("--01-30", "2013-01-30") == .toMap("2013-01-30") && decide("2013-01-30", "--01-30") == .out("2013-01-30"), "a missing year is still filled in either way")
        check(decide("", "2013-01-30") == .toMap("2013-01-30") && decide("2012-01-30", "2013-01-30", ("2013-01-30", "2013-01-30")) == .out("2012-01-30"), "the rest works as before")
    }

    static func onlyYears() async throws {
        let shared = PretendServer()
        let place = folder()
        let one = phone(place, own: shared, shared: PretendServer())
        let house = one.addHouse(latitude: 1, longitude: 2)
        let id = one.addPerson(Card(name: "Alice", phone: "555 010 0199", birthday: "2013"), kind: .child, to: house)
        await one.sync()
        let two = phone(folder(), own: PretendServer(), shared: shared)
        two.join(zone: "NeighborhoodMap", owner: "head")
        await two.sync()
        check(two.person(id)?.birthday?.text == "2013", "a year alone reaches the other phone")
        one.saveNow()
        check(phone(place, own: shared, shared: PretendServer()).person(id)?.birthday?.text == "2013", "and is there after reopening")
        let copy = phone(folder(), own: PretendServer(), shared: PretendServer())
        _ = try copy.restore(one.backup())
        check(copy.houses.first?.people.first?.birthday?.text == "2013", "and in a backup")

        let book = PretendBook(), calendar = PretendCalendar()
        let companion = Companion(folder: place, store: one, book: book, calendar: calendar)
        await companion.setCalendar(true)
        await companion.run()
        var events = await calendar.events
        check(events.isEmpty, "a year alone makes no calendar event")
        one.set(id, .birthday, .text("2013-01-30"))
        await companion.run()
        events = await calendar.events
        check(events[id]?.day == "01-30", "adding the day makes one")
        one.set(id, .birthday, .text("2013"))
        await companion.run()
        events = await calendar.events
        check(events.isEmpty && one.person(id)?.birthday?.text == "2013", "taking the day off removes it and keeps the year")
        one.set(id, .birthday, .text("2013-02-01"))
        await companion.run()
        events = await calendar.events
        check(events[id]?.day == "02-01", "and it can come back")
        one.set(id, .birthday, .text("2013"))
        await companion.setContacts(true)
        await companion.run()
        await companion.run()
        check(one.person(id)?.birthday?.text == "2013" && !companion.isShownByContacts(id), "Contacts leaves the year alone")
    }

    static func kids() async throws {
        let shared = PretendServer()
        let head = phone(folder(), own: shared, shared: PretendServer())
        head.addHouse(latitude: 1, longitude: 2, names: "Ann")
        let first = head.addChild("Ada and Lou, Jr. ", born: Birthday("2020-02-29")!)
        check(head.children.map(\.name) == ["Ada and Lou, Jr. "], "a child's name is kept exactly as typed")
        check(head.houses.count == 1 && head.houses[0].people.count == 1 && head.person(first) == nil, "a child is on no house")
        await head.sync()
        check(shared.fieldNames.isSubset(of: Set(Field.allCases.map(\.rawValue))), "children use no new iCloud fields")

        // The partner had added the same child, and another, before joining.
        let place = folder()
        let partner = phone(place, own: PretendServer(), shared: shared)
        partner.addHouse(latitude: 3, longitude: 4, names: "Bo")
        partner.addChild("ada and lou, jr.", born: Birthday("2020-02-29")!)
        partner.addChild("Max", born: Birthday("2025-05-05")!)
        await partner.sync()
        partner.join(zone: "NeighborhoodMap", owner: "head")
        await partner.sync()
        await head.sync()
        check(partner.children.count == 2 && partner.children == head.children, "joining brings children along, each once")
        check(head.houses.count == 2, "and the houses")

        check(partner.changeChild(first, name: "Ada", born: nil) && head.changeChild(first, name: nil, born: Birthday("2020-03-01")), "either can edit")
        await partner.sync()
        await head.sync()
        await partner.sync()
        check(head.children.first?.name == "Ada" && head.children.first?.birthday?.text == "2020-03-01" && partner.children == head.children,
              "edits to a name and a birthday at once both survive")
        partner.saveNow()
        check(phone(place, own: PretendServer(), shared: shared).children == partner.children, "children are there after reopening")

        let data = try partner.backup()
        let copy = phone(folder(), own: PretendServer(), shared: PretendServer())
        _ = try copy.restore(data)
        _ = try copy.restore(data)
        check(copy.children.map(\.name) == partner.children.map(\.name), "a backup restores children once")
        var old = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        old["children"] = nil
        let older = phone(folder(), own: PretendServer(), shared: PretendServer())
        check(try older.restore(JSONSerialization.data(withJSONObject: old)) == 2 && older.children.isEmpty, "a backup without children still restores")

        head.remove(first)
        await head.sync()
        await partner.sync()
        check(partner.children.map(\.name) == ["Max"] && !partner.changeChild(first, name: "Back", born: nil), "a removed child stays removed")
        shared.gone = true
        await partner.sync()
        partner.keepOwnCopy()
        await partner.sync()
        check(partner.children.map(\.name) == ["Max"] && partner.houses.count == 2, "keeping a copy keeps children")
        partner.startOver()
        check(partner.children.isEmpty && !partner.hasHousehold, "starting over clears them")

        let ask = JoinQuestion(from: "Kim", homes: 0, children: 2, hasHousehold: true, alreadyOn: false)
        check(ask?.message.contains("children") == true, "joining says children come along")
    }

    static func deleting() async throws {
        func files(_ url: URL) -> [String] {
            ((try? FileManager.default.subpathsOfDirectory(atPath: url.path)) ?? []).filter { $0 != "pictures" }.sorted()
        }
        // The head deletes. Nothing changes until iCloud has agreed.
        let own = PretendServer()
        let place = folder()
        let head = phone(place, own: own, shared: PretendServer())
        let id = head.addHouse(latitude: 1, longitude: 2, names: "Ann")
        head.addPhoto(Data([1, 2, 3]), thumbnail: Data([4, 5]), to: id)
        head.addChild("Ada", born: Birthday("2020-01-01")!)
        await head.sync()
        let partnerPlace = folder()
        let partner = phone(partnerPlace, own: PretendServer(), shared: own)
        partner.join(zone: "NeighborhoodMap", owner: "head")
        await partner.sync()
        try Data("{".utf8).write(to: place.appendingPathComponent("map-unreadable-1.json"))
        for trouble in [CloudProblem.offline, .signedOut, .other("No")] {
            own.trouble = trouble
            var refused = false
            do { try await head.deleteFromICloud() } catch { refused = true }
            check(refused && !head.isDeleting && head.houses.count == 1 && head.children.count == 1, "\(trouble) deletes nothing")
        }
        own.trouble = nil
        await head.sync()
        check(head.status == .upToDate && !own.isEmpty, "and the map carries on")

        try await head.deleteFromICloud()
        check(own.isEmpty && head.isDeleting, "the head's map is deleted from iCloud")
        head.addStory("Too late", to: id)
        await head.sync()
        check(own.isEmpty, "nothing is written back meanwhile")
        // The app closes here, before the phone is erased.
        head.saveNow()
        let reopened = phone(place, own: own, shared: PretendServer())
        await reopened.sync()
        check(reopened.isDeleting && own.isEmpty, "after closing partway it asks, and uploads nothing")
        try await reopened.deleteFromICloud()
        reopened.eraseThisPhone()
        reopened.saveNow()
        check(!reopened.hasHousehold && reopened.children.isEmpty && !reopened.isDeleting, "finishing goes back to the welcome page")
        check(files(place) == ["map.json"], "and leaves no pictures or old files")
        await reopened.sync()
        check(own.isEmpty && own.gone && reopened.status == .upToDate, "an empty phone puts nothing in iCloud")
        await partner.sync()
        check(partner.status == .stopped && partner.houses.count == 1 && partner.children.count == 1, "the partner keeps a copy and is told")

        // The same phone can start again.
        reopened.nameHousehold("New")
        reopened.addOurHouse(latitude: 5, longitude: 6, address: "", name: "Sam")
        await reopened.sync()
        check(!own.isEmpty && reopened.houses.count == 1 && reopened.status == .upToDate, "a new household can be started")

        // Called off after iCloud had already deleted it.
        try await reopened.deleteFromICloud()
        reopened.stopDeleting()
        await reopened.sync()
        check(reopened.status == .missing && own.isEmpty && reopened.houses.count == 1, "calling it off late asks before sending the map again")
        reopened.keepOwnCopy()
        await reopened.sync()
        check(reopened.status == .upToDate && !own.isEmpty && reopened.houses.count == 1, "keeping the copy puts it back")

        // A second phone on the same account.
        let otherPlace = folder()
        let other = phone(otherPlace, own: own, shared: PretendServer())
        await other.sync()
        try own.delete()
        await other.sync()
        check(other.status == .missing && own.isEmpty, "another phone on the account asks instead of uploading")
        own.trouble = .offline
        await other.sync()
        other.saveNow()
        check(other.status == .missing && phone(otherPlace, own: own, shared: PretendServer()).status == .missing, "even offline or reopened")
        own.trouble = nil

        // The partner deletes: the household's map stays, their own older one goes.
        let home = PretendServer()
        let keeper = phone(folder(), own: home, shared: PretendServer())
        keeper.addHouse(latitude: 1, longitude: 2, names: "Ann")
        await keeper.sync()
        let older = PretendServer()
        let leaver = phone(folder(), own: older, shared: home)
        leaver.addHouse(latitude: 3, longitude: 4, names: "Bo")
        await leaver.sync()
        leaver.join(zone: "NeighborhoodMap", owner: "keeper")
        await leaver.sync()
        leaver.addHouse(latitude: 5, longitude: 6, names: "Cy")
        older.trouble = .offline
        do { try await leaver.deleteFromICloud() } catch {}
        check(leaver.isDeleting, "a partner who has left but isn't finished is asked")
        older.trouble = nil
        try await leaver.deleteFromICloud()
        leaver.eraseThisPhone()
        await keeper.sync()
        check(older.isEmpty && !leaver.hasHousehold && leaver.home == .mine, "the partner's own map and phone are cleared")
        check(keeper.houses.count == 3 && keeper.status == .upToDate, "the household keeps everything, their last additions too")

        let quitter = phone(folder(), own: PretendServer(), shared: home)
        quitter.join(zone: "NeighborhoodMap", owner: "keeper")
        await quitter.sync()
        home.trouble = .offline
        do { try await quitter.deleteFromICloud() } catch {}
        check(!quitter.isDeleting && quitter.houses.count == 3 && quitter.home != .mine, "a partner who can't leave yet loses nothing")
        home.trouble = nil
    }

    static func forgetting() async throws {
        let place = folder()
        let store = phone(place, own: PretendServer(), shared: PretendServer())
        let house = store.addHouse(latitude: 1, longitude: 2)
        _ = store.addPerson(Card(name: "Ann Lee", phone: "555 010 0123", birthday: "1980-01-02"), kind: .adult, to: house)
        store.addChild("Ada", born: Birthday("2020-01-01")!)
        await store.sync()
        let book = PretendBook(), calendar = PretendCalendar()
        let companion = Companion(folder: place, store: store, book: book, calendar: calendar)
        await companion.setContacts(true)
        await companion.setCalendar(true)
        await companion.run()
        let names = await book.cards.values.map(\.name)
        let events = await calendar.events.values.map(\.title)
        check(names == ["Ann Lee"] && !events.contains { $0.contains("Ada") }, "children stay out of Contacts and Calendar")
        let done = await companion.forget(removingCalendar: true)
        store.eraseThisPhone()
        await companion.run()
        let kept = await book.cards.count
        let removed = await calendar.removed
        check(done && kept == 1 && removed && !companion.contactsOn && !companion.calendarOn && companion.links.isEmpty,
              "deleting the account keeps contacts and turns the switches off")
        check(!FileManager.default.fileExists(atPath: place.appendingPathComponent("apple.json").path), "and forgets the links")
    }
}

actor PretendBook: ContactBook {
    var cards: [String: Card] = [:]
    private func entry(_ card: Card) -> ContactEntry { ContactEntry(name: card.name, phones: [card.phone], birthday: card.birthday, streets: []) }
    func askAccess() async -> Access { .yes }
    func read(_ ids: [String]) async throws -> ContactPage {
        ContactPage(found: cards.filter { ids.contains($0.key) }.mapValues(entry))
    }
    func search(name: String, phone: String) async throws -> [(id: String, entry: ContactEntry)] { [] }
    func add(_ card: Card, street: String) async throws -> String {
        let id = UUID().uuidString
        cards[id] = card
        return id
    }
    func change(_ id: String, to parts: [Part: String], replacing oldPhone: String) async throws -> ContactEntry { entry(cards[id]!) }
}

actor PretendCalendar: BirthdayCalendar {
    var events: [String: BirthdayEvent] = [:]
    var made = false
    var removed = false
    func askAccess() async -> Access { .yes }
    func create() async throws { made = true }
    func read() async throws -> [String: BirthdayEvent]? { made ? events : nil }
    func put(_ event: BirthdayEvent, for person: String) async throws { events[person] = event }
    func remove(_ person: String) async throws { events[person] = nil }
    func removeCalendar() async throws { removed = true; events = [:]; made = false }
}
