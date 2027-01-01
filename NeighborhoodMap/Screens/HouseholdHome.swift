import CloudKit
import MapKit
import SwiftUI

/// Decides what the app opens on: setting up, the household's home page, or the end of a shared map.
struct RootScreen: View {
    @Environment(MapStore.self) private var store
    @State private var path: [MapStart] = []

    var body: some View {
        if store.isDeleting {
            DeletingAccount().storeNotice(store).onAppear { path = [] }
        } else if store.status == .missing {
            MapMissing().onAppear { path = [] }
        } else if store.status == .stopped {
            SharingEnded().onAppear { path = [] }
        } else if store.hasHousehold {
            HouseholdHome(path: $path)
        } else {
            Welcome { path = [.pickOurs(name: $0)] }
        }
    }
}

/// The home page: whose map this is, who shares it, and the way in to the map.
struct HouseholdHome: View {
    private enum Sheet: Identifiable {
        case search, settings, invite, member(Role), addChild, child(Person)
        var id: String {
            switch self {
            case .search: return "search"
            case .settings: return "settings"
            case .invite: return "invite"
            case .member(let role): return role.rawValue
            case .addChild: return "addChild"
            case .child(let child): return child.id
            }
        }
    }

    @Binding var path: [MapStart]
    @Environment(MapStore.self) private var store
    @Environment(HouseholdMembers.self) private var household
    @Environment(\.scenePhase) private var phase

    @State private var sheet: Sheet?
    /// Where to go once the search list has closed.
    @State private var next: MapStart?
    @State private var renaming = false
    @State private var newName = ""
    @State private var today = Date()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    hero
                    VStack(alignment: .leading, spacing: 0) {
                        search
                        heading("Our household")
                        group { people }
                        birthdays
                        latestStory
                        heading("Settings")
                        group {
                            row("gearshape", "Address, Contacts, Calendar and backup") { sheet = .settings }
                        }
                        if let trouble {
                            Text(trouble).font(.subheadline).foregroundStyle(.secondary).padding(12)
                        }
                    }
                    .padding(16)
                }
            }
            .ignoresSafeArea(edges: .top)
            .background(Color(.systemGroupedBackground))
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MapStart.self) { start in
                MapScreen(start: start) { path = [] }
            }
        }
        .task(id: store.home) { await household.refresh(store) }
        .onChange(of: phase) { _, now in
            if now == .active { Task { await household.refresh(store) } }
        }
        .task(id: watching) {
            while watching, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if !Task.isCancelled { await household.refresh(store) }
            }
        }
        .onChange(of: store.houses) { _, _ in
            // The first sign of a new partner is often the houses they bring.
            if watching { Task { await household.refresh(store) } }
        }
        .sheet(item: $sheet, onDismiss: follow) { sheet in
            switch sheet {
            case .search:
                PeopleList(open: { leave(for: .house($0.id)) },
                           goTo: { leave(for: .spot(latitude: $0.latitude, longitude: $0.longitude)) })
            case .settings: SettingsView { self.sheet = nil }
            case .invite: InvitePartner()
            case .member(let role): MemberPage(role: role)
            case .addChild: ChildPage(child: nil)
            case .child(let child): ChildPage(child: child)
            }
        }
        .followsToday($today)
        .alert("Household name", isPresented: $renaming) {
            TextField("The Garcia family", text: $newName)
            Button("Save") { store.nameHousehold(newName) }
            Button("Cancel", role: .cancel) {}
        }
        .alert(Town.name, isPresented: hasMessage) {
            Button("OK") {}
        } message: {
            Text(store.notice ?? "")
        }
    }

    /// Looks out for the partner's answer while this page is open.
    private var watching: Bool { household.isWaiting && store.home == .mine && phase == .active && path.isEmpty }

    // MARK: Pieces

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Text(store.householdName)
                    .font(.system(.title, design: .rounded, weight: .heavy))
                    .shadow(color: .black.opacity(0.6), radius: 4)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    newName = store.household?.name ?? ""
                    renaming = true
                } label: {
                    Image(systemName: "pencil")
                        .font(.headline)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.35), in: Circle())
                }
                .accessibilityLabel("Rename household")
            }
            Spacer(minLength: 90)
            Button { path = [.ours] } label: {
                Text("Open our map")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .background(Paint.green, in: RoundedRectangle(cornerRadius: 14))
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.white)
        .padding(16)
        .padding(.top, 56)
        // Leaves Apple's name on the picture uncovered.
        .padding(.bottom, 18)
        .frame(minHeight: 310)
        .background { Aerial(place: store.ourPlace) }
    }

    private var search: some View {
        Button { sheet = .search } label: {
            Label("Find a name or story", systemImage: "magnifyingglass")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .padding(.horizontal, 14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var people: some View {
        row("person", household.title(.head, store), Role.head.title) { sheet = .member(.head) }
        if !household.canInvite(store) {
            Divider().padding(.leading, 54)
            row("person", household.title(.partner, store), Role.partner.title) { sheet = .member(.partner) }
        } else {
            Divider().padding(.leading, 54)
            row("person.badge.plus", "Invite to household", household.partner == nil ? nil : "Invitation sent",
                color: Paint.link) { sheet = .invite }
        }
        ForEach(store.children) { child in
            Divider().padding(.leading, 54)
            row("figure.child", child.name, child.birthday?.age(on: today)) { sheet = .child(child) }
        }
        Divider().padding(.leading, 54)
        row("plus", "Add a child", color: Paint.link) { sheet = .addChild }
    }

    @ViewBuilder private var birthdays: some View {
        let coming = Array(Coming.list(store.houses, children: store.children, from: today).prefix(3))
        if !coming.isEmpty {
            heading("Birthdays coming up")
            group {
                ForEach(coming) { item in
                    if item.id != coming.first?.id { Divider().padding(.leading, 54) }
                    row("calendar", item.person.name, item.text) {
                        if let house = item.house { path = [.house(house.id)] } else { sheet = .child(item.person) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var latestStory: some View {
        let all = store.houses.flatMap { house in house.stories.map { (house: house, story: $0) } }
        if let latest = all.max(by: { $0.story.created < $1.story.created }) {
            heading("Latest story")
            group {
                row(nil, latest.story.text, latest.house.displayName) { path = [.house(latest.house.id)] }
            }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.leading, 12)
            .padding(.top, 22)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private func group<Rows: View>(@ViewBuilder _ rows: () -> Rows) -> some View {
        VStack(alignment: .leading, spacing: 0, content: rows)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
    }

    private func row(_ icon: String?, _ title: String, _ detail: String? = nil, color: Color = .primary,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                if let icon { Image(systemName: icon).foregroundStyle(Paint.link).frame(width: 28) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(color).lineLimit(4)
                    if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Words

    private var trouble: String? {
        switch store.status {
        case .offline: return "Offline. Changes will send later."
        case .signedOut: return "Sign in to iCloud in Settings to invite your partner."
        case .waiting: return "Fetching the map…"
        case .problem(let text): return text
        default: return nil
        }
    }

    // MARK: Going places

    private func leave(for start: MapStart) {
        next = start
        sheet = nil
    }

    private func follow() {
        if let next { path = [next] }
        next = nil
    }

    /// The map shows its own messages while it is open.
    private var hasMessage: Binding<Bool> {
        Binding(get: { path.isEmpty && sheet == nil && store.notice != nil },
                set: { if !$0 { store.notice = nil } })
    }
}

extension MapStore {
    /// The household's own house, or the first one added if it hasn't been chosen.
    var ourPlace: CLLocationCoordinate2D? {
        if let latitude = household?.latitude, let longitude = household?.longitude {
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
        return houses.first?.place
    }
}

/// A still satellite picture. It is taken once and kept, so it costs no battery and shows offline.
private struct Aerial: View {
    let place: CLLocationCoordinate2D?
    @State private var picture: UIImage?

    private var key: String? { place.map { String(format: "aerial-%.4f_%.4f.jpg", $0.latitude, $0.longitude) } }

    var body: some View {
        Paint.slate
            .overlay(alignment: .bottomLeading) { if let picture { Image(uiImage: picture).resizable().scaledToFill() } }
            .overlay { LinearGradient(colors: [.black.opacity(0.6), .clear, .black.opacity(0.35)],
                                      startPoint: .top, endPoint: .bottom) }
            .clipped()
            .accessibilityHidden(true)
            .task(id: key) { await load() }
    }

    private func load() async {
        guard let place, let key else {
            picture = nil
            return
        }
        let file = URL.cachesDirectory.appendingPathComponent(key)
        if let kept = UIImage(contentsOfFile: file.path) {
            picture = kept
            return
        }
        let options = MKMapSnapshotter.Options()
        options.region = MKCoordinateRegion(center: place, latitudinalMeters: 260, longitudinalMeters: 340)
        options.size = CGSize(width: 440, height: 340)
        options.preferredConfiguration = MKImageryMapConfiguration()
        guard let shot = try? await MKMapSnapshotter(options: options).start(), !Task.isCancelled else { return }
        picture = shot.image
        try? shot.image.jpegData(compressionQuality: 0.85)?.write(to: file)
    }
}

/// What one of the two people can do, and the way out.
struct MemberPage: View {
    let role: Role

    @Environment(MapStore.self) private var store
    @Environment(HouseholdMembers.self) private var household
    @Environment(\.dismiss) private var dismiss
    @State private var sure = false
    @State private var working = false
    @State private var notice: String?

    private var isMe: Bool { household.isMe(role, store) }

    /// The head can remove the partner. The partner can leave.
    private var canEnd: Bool { role == .partner && (isMe || store.home == .mine) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ability("Add, edit and delete houses, people, stories and photos")
                    ability(role == .head ? "Invite a spouse or partner, or remove them"
                                          : "Leave the household at any time")
                } header: {
                    Text(role.title)
                } footer: {
                    Text(role == .head
                         ? "The map is kept in the head of household's own iCloud. Nobody outside this household can see it."
                         : "Only the head of household can invite or remove someone.")
                }
                if canEnd {
                    Section {
                        Button(isMe ? "Leave household" : "Remove from household", role: .destructive) { sure = true }
                            .disabled(working)
                    } footer: {
                        Text(ending)
                    }
                }
            }
            .navigationTitle(household.title(role, store))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog(isMe ? "Leave this household?" : "Remove your partner?",
                                isPresented: $sure, titleVisibility: .visible) {
                Button(isMe ? "Leave" : "Remove", role: .destructive, action: end)
            } message: {
                Text(ending)
            }
            .alert(Town.name, isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK") {}
            } message: {
                Text(notice ?? "")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var ending: String {
        (isMe ? "You keep" : "They keep")
            + " a copy of the map as it is now. After that, neither of you sees the other's changes."
    }

    private func ability(_ text: String) -> some View {
        Label { Text(text) } icon: { Image(systemName: "checkmark").foregroundStyle(Paint.link) }
    }

    private func end() {
        working = true
        Task {
            do {
                if isMe { try await household.leave(store) } else { try await household.removePartner(store) }
                dismiss()
            } catch {
                notice = "That didn't work: \(error.localizedDescription)"
            }
            working = false
        }
    }
}

/// Sends, repeats or cancels the one invitation.
struct InvitePartner: View {
    private struct Invitation: Identifiable {
        let share: CKShare
        var id: String { share.recordID.recordName }
    }

    @Environment(MapStore.self) private var store
    @Environment(HouseholdMembers.self) private var household
    @Environment(\.dismiss) private var dismiss
    @State private var invitation: Invitation?
    @State private var working = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if household.partner == nil {
                        Button(action: invite) {
                            HStack {
                                Text("Send an invitation")
                                Spacer()
                                if working { ProgressView() }
                            }
                        }
                    } else {
                        if let link = household.membership.invitation {
                            ShareLink("Send it again", item: link)
                        }
                        Button("Cancel the invitation", role: .destructive, action: cancel)
                    }
                } header: {
                    Text(household.partner == nil ? "Your partner" : "Sent. Waiting for them to accept.")
                } footer: {
                    Text("Your partner joins as spouse/partner, and sees and edits everything on your map. "
                         + "A household has two people at most.")
                }
                .disabled(working)
            }
            .navigationTitle("Invite to household")
            .onChange(of: household.partner?.joined) { _, joined in
                // Once they're in, this page would offer to cancel a partner.
                if joined == true { dismiss() }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .sheet(item: $invitation, onDismiss: check) { item in
                InvitationSheet(share: item.share) { notice = $0 }.ignoresSafeArea()
            }
            .alert(Town.name, isPresented: Binding(get: { notice != nil && invitation == nil },
                                                      set: { if !$0 { notice = nil } })) {
                Button("OK") {}
            } message: {
                Text(notice ?? "")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func invite() {
        guard let cloud = store.cloud as? ICloud else { return }
        run { invitation = Invitation(share: try await cloud.invitation()) }
    }

    /// Apple's sheet lets you add several people, so extras are taken back when it closes.
    private func check() {
        run {
            if try await household.keepOnePartner(store) > 0 {
                notice = "A household has two people at most, so only one invitation was kept."
            }
        }
    }

    private func cancel() { run { try await household.removePartner(store, onlyInvited: true) } }

    private func run(_ work: @escaping () async throws -> Void) {
        working = true
        Task {
            do { try await work() } catch { notice = error.localizedDescription }
            working = false
        }
    }
}
