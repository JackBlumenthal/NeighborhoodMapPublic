import SwiftUI

/// The big heading, picture and buttons shared by the pages before there is a household.
struct FrontPage<Buttons: View>: View {
    /// Left out where there are boxes to type in, to make room for the keyboard.
    var icon: String?
    let title: String
    let detail: String
    @ViewBuilder let buttons: Buttons

    var body: some View {
        GeometryReader { space in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let icon {
                        Image(systemName: icon)
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 66, height: 66)
                            .background(Paint.green, in: RoundedRectangle(cornerRadius: 16))
                            .accessibilityHidden(true)
                        Spacer(minLength: 32)
                    }
                    Text(title).font(.system(.largeTitle, design: .rounded, weight: .heavy))
                    Text(detail).foregroundStyle(.secondary).padding(.bottom, 8)
                    buttons
                }
                .padding(22)
                .frame(maxWidth: .infinity, minHeight: space.size.height, alignment: .topLeading)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Color(.systemGroupedBackground))
    }
}

extension View {
    /// Messages from the map, on the pages that come before it.
    func storeNotice(_ store: MapStore) -> some View {
        alert(Town.name, isPresented: Binding(get: { store.notice != nil }, set: { if !$0 { store.notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(store.notice ?? "")
        }
    }
}

struct BigButton: View {
    let title: String
    var main = false
    var red = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .foregroundStyle(main ? .white : red ? .red : Paint.link)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 52)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(main ? Paint.green : Color(.secondarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
    }
}

/// The first launch: start a household, or join a partner's.
struct Welcome: View {
    enum Step { case first, start, invited }
    private enum Box { case household, firstName, address }

    /// Called when the address wasn't found, with the first name to put in the house picked on the map.
    let pickOnMap: (String) -> Void

    @Environment(MapStore.self) private var store
    @State private var step = Step.first
    @State private var household = ""
    @State private var firstName = ""
    @State private var address = ""
    @State private var looking = false
    @FocusState private var box: Box?
    @State private var found: HomeAddress?
    @State private var confirming = false
    @State private var notFound = false
    @State private var problem = ""
    /// iCloud has had long enough to answer.
    @State private var slow = false

    var body: some View {
        Group {
            switch step {
            case .first: first
            case .start: start
            case .invited: invited
            }
        }
        .storeNotice(store)
        .task {
            try? await Task.sleep(nanoseconds: 15_000_000_000)
            slow = true
        }
    }

    private var first: some View {
        FrontPage(icon: "house.fill", title: "Know your neighbors, together",
                  detail: "A private map of your neighborhood for you and your spouse or partner.") {
            if checking {
                ProgressView("Checking iCloud for your map…").frame(maxWidth: .infinity, minHeight: 52)
            }
            BigButton(title: "Start a household", main: true) { step = .start }
                .disabled(checking && !slow)
                .opacity(checking && !slow ? 0.5 : 1)
            if checking, slow {
                Text("iCloud is taking a while. You can start now. If you already have a map, it will appear.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            BigButton(title: "I was invited") { step = .invited }
            if store.status == .signedOut {
                Text("Sign in to iCloud in Settings so the two of you can use one map.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var checking: Bool { store.status == .starting || store.status == .waiting }

    private var invited: some View {
        FrontPage(icon: "person.2.fill", title: "Open your invitation",
                  detail: "Ask your partner to tap “Invite to household” on their home page. "
                      + "When their text arrives, tap the link in it on this phone and you'll join their map.") {
            BigButton(title: "Back") { step = .first }
        }
    }

    private var start: some View {
        FrontPage(title: "Start a household",
                  detail: "You'll be head of household. You can invite your partner next.") {
            entry("Household name", "The Garcia family", $household, .household, then: .firstName).textInputAutocapitalization(.words)
            entry("Your first name", "Maya", $firstName, .firstName, then: .address).textContentType(.givenName).textInputAutocapitalization(.words)
            entry("Home address", "12 Oak Street, or a zip code", $address, .address, then: nil).textContentType(.fullStreetAddress)
            if !Town.home.isEmpty {
                Text("Leave the address blank to use \(Town.home).").font(.footnote).foregroundStyle(.secondary)
            }
            BigButton(title: looking ? "Looking…" : "Create our map", main: true, action: find)
                .disabled(!ready)
                .opacity(ready || looking ? 1 : 0.5)
            BigButton(title: "Back") { step = .first }
        }
        .alert("Is this your home?", isPresented: $confirming, presenting: found) { place in
            Button("Yes") { create(place) }
            Button("No", role: .cancel) {}
        } message: { place in
            Text(place.full)
        }
        .alert("We couldn't look up that address", isPresented: $notFound) {
            Button("Pick it on the map") {
                guard !store.hasHousehold else { return }
                store.nameHousehold(household)
                pickOnMap(clean(firstName))
            }
            Button("Try again", role: .cancel) {}
        } message: {
            Text(problem + " You can also carry on and tap your house on the map.")
        }
    }

    private var ready: Bool { !looking && !clean(firstName).isEmpty && !(clean(address).isEmpty && Town.home.isEmpty) }

    private func entry(_ title: String, _ example: String, _ text: Binding<String>,
                       _ this: Box, then next: Box?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            TextField(example, text: text)
                .autocorrectionDisabled()
                .focused($box, equals: this)
                .submitLabel(next == nil ? .go : .next)
                .onSubmit { if let next { box = next } else { find() } }
                .accessibilityLabel(title)
                .padding(12)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func find() {
        guard ready else { return }
        box = nil
        looking = true
        Task {
            do {
                let typed = clean(address)
                found = try await typed.isEmpty ? Finder.home(Town.home, townIsEnough: true) : Finder.home(typed)
                confirming = true
            } catch {
                problem = error.localizedDescription
                notFound = true
            }
            looking = false
        }
    }

    private func create(_ place: HomeAddress) {
        // The map may have arrived from iCloud while the question was on the screen.
        guard !store.hasHousehold else { return }
        // The middle of a zip code isn't anyone's house, so it gets no name label.
        if !place.street.isEmpty {
            store.addOurHouse(latitude: place.latitude, longitude: place.longitude,
                              address: place.street, name: clean(firstName))
        }
        store.placeHousehold(latitude: place.latitude, longitude: place.longitude, address: place.full)
        store.nameHousehold(household)
    }
}

/// Shown to a partner who has left or been removed.
struct SharingEnded: View {
    @Environment(MapStore.self) private var store
    @State private var sure = false

    var body: some View {
        let homes = store.houses.count
        FrontPage(icon: "person.2.fill", title: "You're no longer in this household",
                  detail: "Your phone still has a copy of the map with \(homes) \(homes == 1 ? "home" : "homes"). "
                      + "It won't get new changes.") {
            BigButton(title: "Start my own household with the copy", main: true) { store.keepOwnCopy() }
            BigButton(title: "Start over without it", red: true) { sure = true }
        }
        .storeNotice(store)
        .confirmationDialog("Erase this phone's copy?", isPresented: $sure, titleVisibility: .visible) {
            Button("Erase and start over", role: .destructive) { store.startOver() }
        } message: {
            Text("The copy can't be brought back. The other phone's map isn't affected.")
        }
    }
}
