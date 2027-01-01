import MapKit
import SwiftUI

/// A birthday in the next 30 days.
struct Coming: Identifiable {
    let person: Person
    /// Nil for the household's own children.
    let house: House?
    let days: Int
    let when: Date
    let turning: Int?
    var id: String { person.id }

    static func list(_ houses: [House], children: [Person] = [], from today: Date = Date()) -> [Coming] {
        var list: [Coming] = []
        func day(_ person: Person) -> String { person.sameName + "|" + (person.birthday?.date.map(Merge.day) ?? "") }
        // A child may also be written on the family's own house. Once is enough.
        let onHouses = Set(houses.flatMap(\.people).map(day))
        for child in children where !onHouses.contains(day(child)) {
            guard let birthday = child.birthday, let days = birthday.daysAway(from: today), days <= 30,
                  let when = birthday.next(from: today) else { continue }
            list.append(Coming(person: child, house: nil, days: days, when: when, turning: birthday.turning(from: today)))
        }
        for house in houses {
            for person in house.people {
                guard let birthday = person.birthday,
                      let days = birthday.daysAway(from: today), days <= 30,
                      let when = birthday.next(from: today) else { continue }
                list.append(Coming(person: person, house: house, days: days, when: when,
                                   turning: birthday.turning(from: today)))
            }
        }
        return list.sorted { ($0.days, $0.person.name) < ($1.days, $1.person.name) }
    }

    var text: String {
        let day: String
        switch days {
        case 0: day = "Today"
        case 1: day = "Tomorrow"
        default: day = when.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
        }
        if let turning { return day + ", turning \(turning)" }
        return day
    }
}

/// Search across names, stories and addresses, with upcoming birthdays on top.
struct PeopleList: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MapStore.self) private var store
    let open: (House) -> Void
    let goTo: (CLLocationCoordinate2D) -> Void

    @State private var query = ""
    @State private var places: [MKMapItem] = []

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var matches: [House] {
        let found = trimmed.isEmpty
            ? store.houses
            : store.houses.filter { $0.searchText.localizedCaseInsensitiveContains(trimmed) }
        return found.sorted {
            $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
        }
    }

    private var birthdays: [Coming] { Coming.list(store.houses, children: store.children) }

    var body: some View {
        NavigationStack {
            List {
                if trimmed.isEmpty, !birthdays.isEmpty {
                    Section("Birthdays in the next 30 days") {
                        ForEach(birthdays) { item in
                            // Your own children are on the home page, not on a house.
                            if let house = item.house {
                                Button { open(house) } label: { birthday(item) }
                            } else {
                                birthday(item)
                            }
                        }
                    }
                }
                if !matches.isEmpty {
                    Section("On your map") {
                        ForEach(matches) { house in
                            Button { open(house) } label: { row(house) }
                        }
                    }
                }
                if !trimmed.isEmpty, !places.isEmpty {
                    Section("Go to a place") {
                        ForEach(places, id: \.self) { place in
                            Button { goTo(place.placemark.coordinate) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(place.name ?? "Place").foregroundStyle(.primary)
                                    Text(place.placemark.title ?? "").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if matches.isEmpty && places.isEmpty {
                    if trimmed.isEmpty {
                        ContentUnavailableView("No houses yet", systemImage: "house",
                                               description: Text("Search for your street, or tap a house on the map."))
                    } else {
                        ContentUnavailableView.search(text: trimmed)
                    }
                }
            }
            .navigationTitle("Neighbors")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Name, story or address")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .task(id: trimmed) { await findPlaces() }
        }
    }

    private func birthday(_ item: Coming) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(item.person.name).foregroundStyle(.primary)
            Text(item.text).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    private func row(_ house: House) -> some View {
        HStack(spacing: 12) {
            Circle().fill(Paint.house(house.color)).frame(width: 14, height: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(house.displayName).foregroundStyle(.primary)
                if !house.address.isEmpty, house.address != house.displayName {
                    Text(house.address).font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Waits for a pause in typing, then looks near where the map was last.
    private func findPlaces() async {
        guard trimmed.count >= 3 else {
            places = []
            return
        }
        try? await Task.sleep(for: .milliseconds(400))
        if Task.isCancelled { return }
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = trimmed
        if let region = LastView.load() { request.region = region }
        request.resultTypes = .address
        let response = try? await MKLocalSearch(request: request).start()
        if !Task.isCancelled { places = Array((response?.mapItems ?? []).prefix(6)) }
    }
}
