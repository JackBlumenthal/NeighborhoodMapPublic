import Foundation
import Observation

/// Keeps the map on this phone and in step with the other one.
///
/// Every edit is saved here first, then sent within a fraction of a second.
/// While the app is open it also asks for news, so the other phone's edits show up
/// even if Apple's push alert is late: every two seconds while either of you is
/// making changes, and every 30 seconds once things go quiet, to save battery.
@MainActor
@Observable
final class MapStore {
    enum Status: Equatable {
        case starting, upToDate, offline, signedOut, waiting, stopped
        /// This phone's own map has been deleted from iCloud, perhaps on another phone.
        case missing
        case problem(String)
    }

    private(set) var houses: [House] = []
    private(set) var household: Household?
    /// The household's own children. They have no account and are on no house.
    private(set) var children: [Person] = []
    /// The account is being deleted, so nothing is sent or fetched.
    private(set) var isDeleting = false
    /// False only on a phone that hasn't started or joined a map yet.
    private(set) var hasHousehold = false
    private(set) var status = Status.starting
    private(set) var lastSync: Date?
    private(set) var home = Home.mine
    var notice: String?

    /// Everything that must survive closing the app.
    private struct Saved: Codable {
        var home = Home.mine
        var items: [String: [Field: Value]] = [:]
        /// Fields not yet sent, each with the number of the edit that changed it.
        var unsent: [String: [Field: Int]] = [:]
        var edits = 0
        var token: Data?
        /// Records brought along to a map just joined, until we know which of them it already has.
        var arriving: Set<String> = []
        /// Which iCloud this was last in step with. Missing in files from before there were two.
        var server: String?
        /// Whether this map has ever been read to the end. Missing in files from older versions.
        var read: Bool? = false
        /// Whether that first reading turned up a household or a house.
        var foundMap: Bool?
        /// The house made while setting up, before iCloud had answered.
        var starter: Starter?
        /// The shared map has ended, and whether that was because this phone left it.
        var ended: Bool?
        var left: Bool?
        /// Deleting the account has begun. Until it is finished or called off, nothing syncs.
        var deleting: Bool?
    }

    private struct Starter: Codable {
        var house: String
        var records: Set<String>
        /// Later edits mean someone has worked on it.
        var edit: Int
    }

    /// Until this is true, iCloud may hold a map this phone doesn't know about.
    private var hasRead: Bool { saved.read ?? (saved.token != nil) }

    @ObservationIgnored private var saved = Saved()
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let connect: (Home) -> Cloud
    @ObservationIgnored private(set) var cloud: Cloud
    @ObservationIgnored private var mapNumber = 0
    @ObservationIgnored private var isSyncing = false
    @ObservationIgnored private var syncAgain = false
    @ObservationIgnored private var waitUntil = Date.distantPast
    @ObservationIgnored private var sendSoon: Task<Void, Never>?
    @ObservationIgnored private var saveSoon: Task<Void, Never>?
    @ObservationIgnored private var polling: Task<Void, Never>?
    /// When either phone last changed something, and when this one last asked for news.
    @ObservationIgnored private var lastActivity = ContinuousClock.now
    @ObservationIgnored private var lastCheck = ContinuousClock.now

    private var savedURL: URL { folder.appendingPathComponent("map.json") }
    private var pictures: URL { folder.appendingPathComponent("pictures", isDirectory: true) }

    /// Apple keeps separate iCloud data for apps run from Xcode ("test") and from TestFlight ("live").
    init(folder: URL, server: String = "test", connect: @escaping (Home) -> Cloud) {
        self.folder = folder
        self.connect = connect
        var problem: String?
        var loaded = Saved()
        let file = folder.appendingPathComponent("map.json")
        do {
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent("pictures", isDirectory: true), withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                loaded = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
            }
        } catch {
            // Keep the unreadable file, and let iCloud fill the map again.
            let aside = folder.appendingPathComponent("map-unreadable-\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.moveItem(at: file, to: aside)
            problem = "The saved map could not be read, so it is being fetched again from iCloud."
        }
        if (loaded.server ?? "test") != server {
            // Same phone, other iCloud: read what it has first, then add whatever is missing.
            loaded.token = nil
            loaded.read = false
            loaded.arriving = Set(loaded.items.filter { $0.value[.gone] != .number(1) }.keys)
        }
        loaded.server = server
        if !(loaded.read ?? (loaded.token != nil)), loaded.unsent[Household.id] != nil {
            // An older version would have sent this without looking first.
            loaded.unsent[Household.id] = nil
            loaded.arriving.insert(Household.id)
        }
        cloud = connect(loaded.home)
        saved = loaded
        home = loaded.home
        notice = problem
        if loaded.ended == true { status = endedStatus }
        isDeleting = loaded.deleting == true
        rebuild()
    }

    // MARK: Reading

    func house(_ id: String) -> House? { houses.first { $0.id == id } }

    func person(_ id: String) -> Person? {
        for house in houses { if let found = house.people.first(where: { $0.id == id }) { return found } }
        return nil
    }

    func text(_ id: String, _ field: Field) -> String {
        if case .text(let text)? = saved.items[id]?[field] { return text }
        return ""
    }

    func picture(_ name: String) -> URL? {
        name.isEmpty ? nil : pictures.appendingPathComponent(name)
    }

    var householdName: String {
        guard let name = household?.name, !name.isEmpty else { return "Our household" }
        return name
    }

    /// What a map that has ended is called: someone else's stopped, or one's own went missing.
    private var endedStatus: Status { home == .mine ? .missing : .stopped }

    var hasUnsent: Bool { !saved.unsent.isEmpty }

    // MARK: Editing

    @discardableResult
    func addHouse(latitude: Double, longitude: Double, address: String = "", names: String = "") -> String {
        let id = create("house", in: nil, [
            .address: .text(address), .latitude: .number(latitude), .longitude: .number(longitude), .color: .number(0)
        ])
        addPeople(names, kind: .adult, to: id)
        return id
    }

    /// Adds the household's own house while setting up. If it turns out iCloud already holds a map,
    /// this one is taken away again, unless someone has added to it.
    @discardableResult
    func addOurHouse(latitude: Double, longitude: Double, address: String, name: String) -> String {
        let known = Set(saved.items.keys)
        let id = addHouse(latitude: latitude, longitude: longitude, address: address, names: name)
        set(id, .color, .number(2))
        if !hasRead {
            saved.starter = Starter(house: id, records: Set(saved.items.keys).subtracting(known), edit: saved.edits)
        }
        return id
    }

    func addPeople(_ names: String, kind: Kind, to house: String) {
        for name in Names.split(names) {
            create("person", in: house, [
                .name: .text(name), .kind: .text(kind.rawValue),
                .phone: .text(""), .birthday: .text(""), .note: .text("")
            ])
        }
    }

    /// Adds one person with details, taking the name exactly as given.
    func addPerson(_ card: Card, kind: Kind, to house: String) -> String {
        create("person", in: house, [
            .name: .text(card.name), .kind: .text(kind.rawValue), .phone: .text(card.phone),
            .birthday: .text(card.birthday), .note: .text("")
        ])
    }

    /// Adds a child of the household. The name is kept exactly as typed.
    @discardableResult
    func addChild(_ name: String, born: Birthday) -> String {
        create("person", in: Household.id, [
            .name: .text(name), .kind: .text(Kind.child.rawValue),
            .phone: .text(""), .birthday: .text(born.text), .note: .text("")
        ])
    }

    /// Changes only what is given, and says whether the child is still there to change.
    func changeChild(_ id: String, name: String?, born: Birthday?) -> Bool {
        guard children.contains(where: { $0.id == id }) else { return false }
        var fields: [Field: Value] = [:]
        if let name { fields[.name] = .text(name) }
        if let born { fields[.birthday] = .text(born.text) }
        edit(id, fields)
        return true
    }

    func addStory(_ text: String, to house: String) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty { create("story", in: house, [.text: .text(clean)]) }
    }

    func addPhoto(_ image: Data, thumbnail: Data, to house: String) {
        do {
            create("photo", in: house, [
                .image: .file(try keep(image)), .thumbnail: .file(try keep(thumbnail))
            ])
        } catch {
            notice = "That photo could not be saved: \(error.localizedDescription)"
        }
    }

    func nameHousehold(_ name: String) {
        editHousehold([.name: .text(name.trimmingCharacters(in: .whitespacesAndNewlines))])
    }

    /// Says where the household lives. Houses on the map stay exactly as they are.
    func placeHousehold(latitude: Double, longitude: Double, address: String) {
        editHousehold([.latitude: .number(latitude), .longitude: .number(longitude), .address: .text(address)])
    }

    private func editHousehold(_ fields: [Field: Value]) {
        // The fields go together, so one phone's address can't end up with the other one's place.
        var all = fields
        if let item = saved.items[Household.id] {
            guard fields.contains(where: { item[$0.key] != $0.value }) else { return }
        } else {
            all[.type] = .text("household")
            all[.created] = .number(Date().timeIntervalSince1970)
        }
        record(Household.id, all)
        if !hasRead {
            // There may be a household in iCloud already. Look first: this one only fills its gaps.
            saved.unsent[Household.id] = nil
            saved.arriving.insert(Household.id)
        }
        changed()
    }

    func set(_ id: String, _ field: Field, _ value: Value) { edit(id, [field: value]) }

    func move(_ house: String, latitude: Double, longitude: Double) {
        edit(house, [.latitude: .number(latitude), .longitude: .number(longitude)])
    }

    /// Removing leaves an empty marker behind, so a late edit on the other phone can't bring it back.
    func remove(_ id: String) {
        guard let item = saved.items[id] else { return }
        if item[.type] == .text("house") {
            for (child, fields) in saved.items where fields[.house] == .text(id) { erase(child) }
        }
        erase(id)
        changed()
    }

    private func erase(_ id: String) {
        guard let item = saved.items[id], item[.gone] != .number(1) else { return }
        var blank: [Field: Value] = [.gone: .number(1)]
        for (field, value) in item {
            switch (field, value) {
            case (.type, _), (.house, _): continue
            case (_, .text): blank[field] = .text("")
            case (_, .file): blank[field] = .file("")
            case (_, .number): continue
            }
        }
        record(id, blank)
    }

    @discardableResult
    private func create(_ type: String, in house: String?, _ fields: [Field: Value],
                        id: String = UUID().uuidString, created: Double? = nil) -> String {
        var all = fields
        all[.type] = .text(type)
        all[.created] = .number(created ?? Date().timeIntervalSince1970)
        if let house { all[.house] = .text(house) }
        record(id, all)
        changed()
        return id
    }

    private func edit(_ id: String, _ fields: [Field: Value]) {
        guard let item = saved.items[id], item[.gone] != .number(1) else { return }
        let different = fields.filter { item[$0.key] != $0.value }
        guard !different.isEmpty else { return }
        record(id, different)
        changed()
    }

    private func record(_ id: String, _ fields: [Field: Value]) {
        saved.edits += 1
        for (field, value) in fields {
            if case .file(let old)? = saved.items[id]?[field] { discard(old) }
            saved.items[id, default: [:]][field] = value
            saved.unsent[id, default: [:]][field] = saved.edits
        }
    }

    private func changed() {
        rebuild()
        saveShortly()
        sendShortly()
    }

    /// Turns the records into the houses the screens draw.
    private func rebuild() {
        var found: [String: House] = [:]
        for (id, item) in saved.items where item[.type] == .text("house") && item[.gone] != .number(1) {
            found[id] = House(id: id, address: item.text(.address), latitude: item.number(.latitude),
                              longitude: item.number(.longitude), color: Int(item.number(.color)),
                              created: item.number(.created))
        }
        var kids: [Person] = []
        for (id, item) in saved.items where item[.gone] != .number(1) {
            let house = item.text(.house)
            if house == Household.id, item.text(.type) == "person" {
                kids.append(Person(id: id, name: item.text(.name), kind: .child, phone: "",
                                   birthday: Birthday(item.text(.birthday)), note: "", created: item.number(.created)))
            }
            guard found[house] != nil else { continue }
            let created = item.number(.created)
            switch item.text(.type) {
            case "person":
                found[house]?.people.append(Person(
                    id: id, name: item.text(.name), kind: Kind(rawValue: item.text(.kind)) ?? .adult,
                    phone: item.text(.phone), birthday: Birthday(item.text(.birthday)),
                    note: item.text(.note), created: created))
            case "story":
                found[house]?.stories.append(Story(id: id, text: item.text(.text), created: created))
            case "photo":
                found[house]?.photos.append(Photo(
                    id: id, image: item.file(.image), thumbnail: item.file(.thumbnail), created: created))
            default: continue
            }
        }
        let rank: [Kind: Int] = [.adult: 0, .child: 1, .pet: 2]
        for id in Array(found.keys) {
            found[id]?.people.sort {
                (rank[$0.kind] ?? 0, $0.created, $0.id) < (rank[$1.kind] ?? 0, $1.created, $1.id)
            }
            found[id]?.stories.sort { ($0.created, $0.id) > ($1.created, $1.id) }
            found[id]?.photos.sort { ($0.created, $0.id) > ($1.created, $1.id) }
        }
        let fresh = found.values.sorted { ($0.created, $0.id) < ($1.created, $1.id) }
        if fresh != houses { houses = fresh }
        // Oldest first.
        kids.sort { ($0.birthday?.text ?? "", $0.created, $0.id) < ($1.birthday?.text ?? "", $1.created, $1.id) }
        if kids != children { children = kids }

        let ours = saved.items[Household.id].map { item in
            Household(name: item.text(.name), address: item.text(.address),
                      latitude: item[.latitude] == nil ? nil : item.number(.latitude),
                      longitude: item[.longitude] == nil ? nil : item.number(.longitude))
        }
        if ours != household { household = ours }
        // Any record counts, deleted ones too: someone who removes their last house isn't new here.
        let started = home != .mine || !saved.items.isEmpty
        if started != hasHousehold { hasHousehold = started }
    }

    // MARK: Files

    private func keep(_ data: Data) throws -> String {
        let name = UUID().uuidString + ".jpg"
        try data.write(to: pictures.appendingPathComponent(name), options: .atomic)
        return name
    }

    private func discard(_ name: String) {
        if !name.isEmpty { try? FileManager.default.removeItem(at: pictures.appendingPathComponent(name)) }
    }

    private func saveShortly() {
        guard saveSoon == nil else { return }
        saveSoon = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 200_000_000)
            self?.saveNow()
        }
    }

    /// Writes the map to this phone and says whether that worked.
    @discardableResult
    func saveNow() -> Bool {
        saveSoon?.cancel()
        saveSoon = nil
        do {
            try JSONEncoder().encode(saved).write(to: savedURL, options: .atomic)
            return true
        } catch {
            notice = "The map could not be saved on this phone: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: Staying in step

    /// Call when the app comes to the front. Checks for news often at first and after any
    /// change, then only now and then once nothing has changed for a while.
    func start(every seconds: Double = 2, whenQuiet quiet: Double = 30, quietAfter calm: Double = 60) {
        polling?.cancel()
        lastActivity = .now
        polling = Task { [weak self] in
            await self?.sync()
            while !Task.isCancelled {
                // Waking up costs next to nothing. It's the asking that uses the battery.
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                let now = ContinuousClock.now
                if now - self.lastActivity < .seconds(calm) || now - self.lastCheck >= .seconds(quiet) {
                    await self.sync()
                }
            }
        }
    }

    /// Call when the app leaves the front. Sends anything still waiting.
    func pause() async {
        polling?.cancel()
        polling = nil
        saveNow()
        if hasUnsent { await sync() }
        saveNow()
    }

    private func sendShortly() {
        lastActivity = .now
        guard sendSoon == nil else { return }
        sendSoon = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard let self else { return }
            self.sendSoon = nil
            if self.isSyncing { self.syncAgain = true } else { await self.sync() }
        }
    }

    /// Sends what's new here, then collects what's new there. Only one runs at a time.
    func sync() async {
        guard !isSyncing, saved.left != true, saved.deleting != true, Date() >= waitUntil else { return }
        isSyncing = true
        lastCheck = .now
        defer { isSyncing = false }
        var rounds = 0
        repeat {
            syncAgain = false
            rounds += 1
            let map = mapNumber
            do {
                if !saved.arriving.isEmpty || !hasRead {
                    // Read a map that's new to this phone first, so nothing here can overwrite it.
                    try await collect(map)
                    finishArriving()
                }
                try await send(map)
                try await collect(map)
                if map == mapNumber {
                    saved.ended = nil
                    show(.upToDate)
                    lastSync = Date()
                }
            } catch is CancellationError {
                // The phone switched maps partway. Go round again on the new one.
                if map != mapNumber { syncAgain = true }
            } catch {
                guard map == mapNumber else {
                    syncAgain = true
                    continue
                }
                await recover(from: error as? CloudProblem ?? .other(error.localizedDescription))
            }
        } while syncAgain && rounds < 5 && saved.deleting != true
    }

    /// Sets the status only when it changes, so the map doesn't redraw at every check.
    private func show(_ next: Status) { if status != next { status = next } }

    /// Sends what's waiting, letting a sync that is already running finish first.
    func sendEverything() async {
        while isSyncing { try? await Task.sleep(nanoseconds: 100_000_000) }
        await sync()
    }

    /// Trouble reaching iCloud doesn't change that a shared map has ended.
    private func trouble(_ next: Status) { show(saved.ended == true ? endedStatus : next) }

    private func recover(from problem: CloudProblem) async {
        switch problem {
        case .offline: trouble(.offline)
        case .signedOut: trouble(.signedOut)
        case .busy(let seconds): waitUntil = Date().addingTimeInterval(min(max(seconds, 1), 60))
        case .full: trouble(.problem("Your iCloud storage is full, so changes aren't reaching the other phone."))
        case .readOnly: trouble(.problem("You can look at this map but not change it. Ask for permission to edit."))
        case .other(let text): trouble(.problem(text))
        case .expired:
            saved.read = hasRead
            saved.token = nil
            syncAgain = true
        case .noMap where home == .mine && !hasRead && saved.items.isEmpty:
            // Nothing there and nothing here. The map is made once there is something to put on it.
            show(.upToDate)
        case .noMap where home == .mine && !hasRead:
            // First run, or this phone moved to another iCloud. Make the map and send everything.
            let map = mapNumber
            do {
                try await cloud.prepare()
                guard map == mapNumber else { break }
                // What is still waiting for a first look gets sent after it.
                markUnsent(saved.items.keys.filter { !saved.arriving.contains($0) })
                saved.token = nil
                saveShortly()
            } catch {
                show((error as? CloudProblem) == .signedOut ? .signedOut : .offline)
                return
            }
            syncAgain = true
        case .noMap where !hasRead: show(.waiting)
        case .noMap:
            // Someone ended it. Sending it all again could undo a deletion, so ask first.
            saved.ended = true
            saveShortly()
            show(endedStatus)
        }
    }

    private func send(_ map: Int) async throws {
        while !saved.unsent.isEmpty {
            // Words before photos, so a new name never waits behind a big picture.
            let waiting = saved.unsent.keys.sorted { a, b in
                let first = saved.items[a]?[.type] == .text("photo")
                let second = saved.items[b]?[.type] == .text("photo")
                return first == second ? a < b : !first
            }
            let photosNext = saved.items[waiting[0]]?[.type] == .text("photo")
            let batch = waiting.prefix(photosNext ? 4 : 100)
                .filter { photosNext || saved.items[$0]?[.type] != .text("photo") }
            let sending = saved.unsent.filter { batch.contains($0.key) }
            let changes = batch.map { id in
                Change(id: id, fields: wire(id, Array((sending[id] ?? [:]).keys)))
            }
            try await cloud.push(changes)
            guard map == mapNumber else { throw CancellationError() }
            // Anything edited again while it was being sent stays on the list.
            for (id, fields) in sending {
                for (field, edit) in fields where saved.unsent[id]?[field] == edit {
                    saved.unsent[id]?[field] = nil
                }
                if saved.unsent[id]?.isEmpty == true { saved.unsent[id] = nil }
            }
            saveShortly()
        }
    }

    private func wire(_ id: String, _ fields: [Field]) -> [String: Wire] {
        var out: [String: Wire] = [:]
        for field in fields {
            switch saved.items[id]?[field] {
            case .text(let text)?: out[field.rawValue] = .text(text)
            case .number(let number)?: out[field.rawValue] = .number(number)
            case .file(let name)?:
                if name.isEmpty {
                    out[field.rawValue] = .data(Data([0]))
                } else if let data = try? Data(contentsOf: pictures.appendingPathComponent(name)) {
                    out[field.rawValue] = .data(data)
                }
            case nil: continue
            }
        }
        return out
    }

    private func collect(_ map: Int) async throws {
        var more = true
        while more {
            let page = try await cloud.pull(since: saved.token)
            guard map == mapNumber else { throw CancellationError() }
            for change in page.changes { take(change) }
            let moved = page.token != saved.token
            saved.token = page.token
            more = page.more
            if !page.changes.isEmpty {
                lastActivity = .now
                rebuild()
            }
            if moved || !page.changes.isEmpty { saveShortly() }
        }
    }

    /// Accepts news, except for fields changed here and not sent yet.
    private func take(_ change: Change) {
        if saved.arriving.remove(change.id) != nil, change.id == Household.id { fillGaps(change.fields) }
        if !hasRead, change.fields["gone"] != .number(1),
           change.fields["type"] == .text("house") || change.fields["type"] == .text("household") { saved.foundMap = true }
        for (key, value) in change.fields {
            guard let field = Field(rawValue: key), saved.unsent[change.id]?[field] == nil else { continue }
            let current = saved.items[change.id]?[field]
            switch value {
            case .text(let text): saved.items[change.id, default: [:]][field] = .text(text)
            case .number(let number): saved.items[change.id, default: [:]][field] = .number(number)
            case .data(let data):
                var old = ""
                if case .file(let name)? = current { old = name }
                if data.count <= 1 {
                    discard(old)
                    saved.items[change.id, default: [:]][field] = .file("")
                } else {
                    let same = !old.isEmpty
                        && (try? Data(contentsOf: pictures.appendingPathComponent(old))) == data
                    guard !same, let name = try? keep(data) else { continue }
                    discard(old)
                    saved.items[change.id, default: [:]][field] = .file(name)
                }
            }
        }
    }

    /// iCloud already has a household, so what was typed here only adds what it lacks.
    private func fillGaps(_ there: [String: Wire]) {
        saved.unsent[Household.id] = nil
        if there["latitude"] != nil {
            for field in [Field.latitude, .longitude, .address] { saved.items[Household.id]?[field] = nil }
        }
        let missing = (saved.items[Household.id] ?? [:]).keys.filter { there[$0.rawValue] == nil }
        guard !missing.isEmpty else { return }
        saved.edits += 1
        for field in missing { saved.unsent[Household.id, default: [:]][field] = saved.edits }
    }

    /// Takes away the house made while setting up if there was a map all along.
    private func settleStarter() {
        guard let starter = saved.starter else { return }
        saved.starter = nil
        guard saved.foundMap == true else { return }
        let added = saved.items.contains {
            !starter.records.contains($0.key) && $0.value[.house] == .text(starter.house)
        }
        let edited = starter.records.contains { id in
            // The app looks the address up by itself, so that doesn't count.
            (saved.unsent[id] ?? [:]).contains { $0.key != .address && $0.value > starter.edit }
        }
        guard !added, !edited else { return }
        for id in starter.records {
            saved.items[id] = nil
            saved.unsent[id] = nil
        }
        rebuild()
    }

    private func markAllUnsent() { markUnsent(Array(saved.items.keys)) }

    private func markUnsent(_ ids: [String]) {
        saved.edits += 1
        for id in ids {
            for field in (saved.items[id] ?? [:]).keys { saved.unsent[id, default: [:]][field] = saved.edits }
        }
    }

    /// Whatever the joined map doesn't have yet gets added to it.
    private func finishArriving() {
        dropRepeatedChildren()
        markUnsent(saved.arriving.filter { saved.items[$0]?[.gone] != .number(1) })
        saved.arriving = []
        settleStarter()
        saved.read = true
        saveShortly()
    }

    /// Both parents may have added the same child before they shared a map. The one already there stays.
    private func dropRepeatedChildren() {
        let there = children.filter { !saved.arriving.contains($0.id) }.map(\.sameChild)
        for child in children where saved.arriving.contains(child.id) && there.contains(child.sameChild) {
            saved.arriving.remove(child.id)
            // Marked as removed, so it can't come back from an older map of one's own.
            erase(child.id)
        }
        rebuild()
    }

    // MARK: Changing maps

    /// Switches to a map someone shared. Houses already added here come along.
    func join(zone: String, owner: String) {
        let next = Home.joined(zone: zone, owner: owner)
        // Joining the same map again only needs a fresh read of it.
        if next != home {
            saved.unsent = [:]
            // Things deleted on the old map don't count as deleted on this one.
            saved.items = saved.items.filter { $0.value[.gone] != .number(1) }
            // The partner's household name and house apply from here on.
            saved.items[Household.id] = nil
            saved.arriving = Set(saved.items.keys)
        }
        switchMap(to: next)
    }

    /// Carries on alone with a full copy, after a shared map has been stopped.
    func keepOwnCopy() {
        saved.arriving = []
        markAllUnsent()
        switchMap(to: .mine)
    }

    /// The partner has left, so this phone now holds a copy.
    func sharingEnded() {
        guard home != .mine else { return }
        // A sync already under way must not bring the map back.
        mapNumber += 1
        saved.ended = true
        saved.left = true
        show(.stopped)
        saveNow()
    }

    /// Clears this phone's copy of a map that is no longer shared, and goes back to the beginning.
    func startOver() {
        for item in saved.items.values {
            discard(item.file(.image))
            discard(item.file(.thumbnail))
        }
        saved.items = [:]
        saved.unsent = [:]
        saved.arriving = []
        switchMap(to: .mine)
    }

    // MARK: Deleting the account

    /// Deletes this person's map from iCloud, or takes them off the one they joined and deletes any
    /// older map of their own. This phone's copy is untouched until `eraseThisPhone()`.
    /// If iCloud refuses the first step nothing changes, and the app carries on as before.
    func deleteFromICloud() async throws {
        let resuming = saved.deleting == true
        // What a partner added belongs to the household, so the last of it goes out first.
        if !resuming, home != .mine, saved.left != true { await sendEverything() }
        saved.deleting = true
        isDeleting = true
        sendSoon?.cancel()
        while isSyncing { try? await Task.sleep(nanoseconds: 100_000_000) }
        // Written down before anything is deleted, so closing the app now can't bring the map back.
        guard saveNow() else {
            if !resuming { stopDeleting() }
            throw CloudProblem.other("This phone's storage is full, so nothing was deleted.")
        }
        do {
            if home != .mine, saved.left != true {
                try await cloud.leave()
                saved.left = true
                saved.ended = true
                saveNow()
            }
            try await connect(.mine).deleteMap()
        } catch {
            if !resuming, home == .mine || saved.left != true { stopDeleting() }
            throw error
        }
    }

    /// Calls off a deletion that didn't finish. What iCloud has already deleted stays deleted,
    /// and the app then asks what to do with this phone's copy.
    func stopDeleting() {
        saved.deleting = nil
        isDeleting = false
        if saved.left == true { show(.stopped) }
        saveNow()
        sendShortly()
    }

    /// Removes everything about the map from this phone and goes back to the beginning.
    func eraseThisPhone() {
        mapNumber += 1
        saveSoon?.cancel()
        saveSoon = nil
        sendSoon?.cancel()
        let files = FileManager.default
        // The map file goes last: until then it says that deleting isn't finished.
        for item in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where item.lastPathComponent != savedURL.lastPathComponent {
            try? files.removeItem(at: item)
        }
        try? files.createDirectory(at: pictures, withIntermediateDirectories: true)
        var fresh = Saved()
        fresh.server = saved.server
        saved = fresh
        home = .mine
        cloud = connect(.mine)
        waitUntil = .distantPast
        lastSync = nil
        notice = nil
        isDeleting = false
        rebuild()
        show(.starting)
        saveNow()
        sendShortly()
    }

    private func switchMap(to next: Home) {
        mapNumber += 1
        home = next
        saved.home = next
        saved.token = nil
        saved.read = false
        saved.foundMap = nil
        saved.starter = nil
        saved.ended = nil
        saved.left = nil
        cloud = connect(next)
        show(.waiting)
        waitUntil = .distantPast
        rebuild()
        saveNow()
        sendShortly()
    }

    // MARK: Backup

    func backup() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(Backup(houses: houses.map { house in
            Backup.House(
                id: house.id, address: house.address, latitude: house.latitude, longitude: house.longitude,
                color: house.color, created: house.created,
                people: house.people.map {
                    Backup.Person(name: $0.name, kind: $0.kind, phone: $0.phone,
                                  birthday: $0.birthday?.text ?? "", note: $0.note, created: $0.created)
                },
                stories: house.stories.map { Backup.Story(text: $0.text, created: $0.created) },
                photos: try house.photos.compactMap { photo in
                    guard let image = picture(photo.image), let small = picture(photo.thumbnail) else { return nil }
                    return Backup.Photo(image: try Data(contentsOf: image), thumbnail: try Data(contentsOf: small),
                                        created: photo.created)
                }
            )
        }, household: household.map {
            Backup.Household(name: $0.name, address: $0.address, latitude: $0.latitude, longitude: $0.longitude)
        }, children: children.map {
            Backup.Person(name: $0.name, kind: .child, phone: "", birthday: $0.birthday?.text ?? "", note: "",
                          created: $0.created)
        }))
    }

    /// Adds houses from a backup and says how many. Houses already on the map are left alone.
    @discardableResult
    func restore(_ data: Data) throws -> Int {
        let backup = try JSONDecoder().decode(Backup.self, from: data)
        var added = 0
        for old in backup.houses where house(old.id) == nil {
            // A deleted house comes back under a new id, since its old one is marked gone.
            let id = saved.items[old.id] == nil ? old.id : UUID().uuidString
            create("house", in: nil, [
                .address: .text(old.address), .latitude: .number(old.latitude),
                .longitude: .number(old.longitude), .color: .number(Double(old.color))
            ], id: id, created: old.created)
            for person in old.people {
                create("person", in: id, [
                    .name: .text(person.name), .kind: .text(person.kind.rawValue), .phone: .text(person.phone),
                    .birthday: .text(person.birthday), .note: .text(person.note)
                ], created: person.created)
            }
            for story in old.stories { create("story", in: id, [.text: .text(story.text)], created: story.created) }
            for photo in old.photos {
                create("photo", in: id, [
                    .image: .file(try keep(photo.image)), .thumbnail: .file(try keep(photo.thumbnail))
                ], created: photo.created)
            }
            added += 1
        }
        for old in backup.children ?? [] {
            let born = Birthday(old.birthday)
            let same = Person(id: "", name: old.name, kind: .child, phone: "", birthday: born, note: "", created: 0).sameChild
            guard !children.contains(where: { $0.sameChild == same }) else { continue }
            create("person", in: Household.id, [
                .name: .text(old.name), .kind: .text(Kind.child.rawValue), .phone: .text(""),
                .birthday: .text(born?.text ?? ""), .note: .text("")
            ], created: old.created)
        }
        // Fills in what this map doesn't say yet. It never renames a household.
        if let old = backup.household {
            if household?.name.isEmpty ?? true, !old.name.isEmpty { nameHousehold(old.name) }
            if household?.latitude == nil, let latitude = old.latitude, let longitude = old.longitude {
                placeHousehold(latitude: latitude, longitude: longitude, address: old.address ?? "")
            }
        }
        return added
    }
}

private extension Dictionary where Key == Field, Value == NeighborhoodMap.Value {
    func text(_ field: Field) -> String {
        if case .text(let text)? = self[field] { return text }
        return ""
    }
    func number(_ field: Field) -> Double {
        if case .number(let number)? = self[field] { return number }
        return 0
    }
    func file(_ field: Field) -> String {
        if case .file(let name)? = self[field] { return name }
        return ""
    }
}

struct Backup: Codable {
    struct Person: Codable { var name: String; var kind: Kind; var phone, birthday, note: String; var created: Double }
    struct Story: Codable { var text: String; var created: Double }
    struct Photo: Codable { var image, thumbnail: Data; var created: Double }
    struct House: Codable {
        var id, address: String
        var latitude, longitude: Double
        var color: Int
        var created: Double
        var people: [Person]
        var stories: [Story]
        var photos: [Photo]
    }
    struct Household: Codable { var name: String; var address: String?; var latitude, longitude: Double? }
    var houses: [House]
    /// Missing in files from before households had names.
    var household: Household?
    /// Missing in files from before children could be added.
    var children: [Person]?
}
