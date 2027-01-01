import Foundation

// Everything on the map is a small record made of named fields.
// Phones sync field by field, so if one person edits a phone number while
// the other edits a note, both edits survive.

enum Field: String, Codable, CaseIterable {
    case type, house, gone, created
    case address, latitude, longitude, color
    case name, kind, phone, birthday, note
    case text
    case image, thumbnail
}

/// A field as it is kept on the phone. A picture is kept as a file, by name.
enum Value: Codable, Equatable {
    case text(String)
    case number(Double)
    case file(String)
}

/// A field as it travels to and from iCloud.
enum Wire: Equatable, Sendable {
    case text(String)
    case number(Double)
    case data(Data)
}

struct Change: Equatable, Sendable {
    var id: String
    var fields: [String: Wire]
}

/// One page of news from iCloud.
struct Page: Sendable {
    var changes: [Change]
    var token: Data?
    var more: Bool
}

enum CloudProblem: Error, Equatable {
    case offline, signedOut, expired, noMap, full, readOnly
    case busy(seconds: Double)
    case other(String)
}

/// What the sync engine needs from a server. iCloud is one; the tests use a pretend one.
protocol Cloud: AnyObject, Sendable {
    func prepare() async throws
    func push(_ changes: [Change]) async throws
    func pull(since token: Data?) async throws -> Page
    /// Takes this phone off a map someone else owns.
    func leave() async throws
    /// Deletes a map of one's own, which ends sharing it. Fine if there is none.
    func deleteMap() async throws
}

extension Cloud {
    func leave() async throws { throw CloudProblem.other("This map can't be left.") }
    func deleteMap() async throws { throw CloudProblem.other("This map can't be deleted.") }
}

/// Whose map this phone is on.
enum Home: Codable, Equatable, Sendable {
    case mine
    case joined(zone: String, owner: String)
}

// MARK: What the screens show

struct Person: Identifiable, Equatable {
    var id: String
    var name: String
    var kind: Kind
    var phone: String
    var birthday: Birthday?
    var note: String
    var created: Double
}

extension Person {
    /// Two entries for one child look the same here.
    var sameChild: String { sameName + "|" + (birthday?.text ?? "") }
    var sameName: String { name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
}

/// The couple's own details: what they call themselves and where their house is.
struct Household: Equatable {
    /// Always the same, so both phones edit one record.
    static let id = "household"
    var name: String
    var address = ""
    var latitude: Double?
    var longitude: Double?
}

struct Story: Identifiable, Equatable {
    var id: String
    var text: String
    var created: Double
    var date: Date { Date(timeIntervalSince1970: created) }
}

struct Photo: Identifiable, Equatable {
    var id: String
    var image: String
    var thumbnail: String
    var created: Double
}

struct House: Identifiable, Equatable {
    var id: String
    var address: String
    var latitude: Double
    var longitude: Double
    var color: Int
    var created: Double
    var people: [Person] = []
    var stories: [Story] = []
    var photos: [Photo] = []

    var displayName: String {
        let named = people.filter { !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
        return Names.label(
            adults: named.filter { $0.kind == .adult }.map { $0.name },
            others: named.filter { $0.kind != .adult }.map { $0.name },
            address: address
        )
    }

    /// Everything the search box looks through.
    var searchText: String {
        ([address] + people.flatMap { [$0.name, $0.note] } + stories.map { $0.text }).joined(separator: " ")
    }
}
