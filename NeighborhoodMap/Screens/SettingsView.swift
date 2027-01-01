import CloudKit
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    /// Closes Settings and shows the household's home page.
    let goHome: () -> Void

    private enum Page: Identifiable {
        case invite, member(Role), addChild, child(Person)
        var id: String {
            switch self {
            case .invite: return "invite"
            case .member(let role): return role.rawValue
            case .addChild: return "addChild"
            case .child(let child): return child.id
            }
        }
    }

    @Environment(MapStore.self) private var store
    @Environment(HouseholdMembers.self) private var household
    @State private var page: Page?
    @State private var today = Date()
    @Environment(\.dismiss) private var dismiss

    @State private var backup: URL?
    @State private var restoring = false
    @State private var notice: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Household") {
                    member(.head)
                    if household.canInvite(store) {
                        Button { page = .invite } label: {
                            row("person.badge.plus", "Invite to household", household.partner == nil ? nil : "Invitation sent")
                        }
                    } else {
                        member(.partner)
                    }
                    ForEach(store.children) { child in
                        Button { page = .child(child) } label: {
                            row("figure.child", child.name, child.birthday?.age(on: today))
                        }
                    }
                    Button { page = .addChild } label: { row("plus", "Add a child", nil) }
                    NavigationLink {
                        AddressPage()
                    } label: {
                        row("mappin.and.ellipse", "Home address", address)
                    }
                    Button { dismiss(); goHome() } label: { row("house", "Household home page", nil) }
                }
                Section("iCloud") {
                    Text(statusText).foregroundStyle(.secondary)
                }
                AppleSync()
                Section {
                    if let backup {
                        ShareLink("Save or send the backup file", item: backup)
                    } else {
                        Button("Make a backup file", action: makeBackup)
                    }
                    Button("Add houses from a backup") { restoring = true }
                } header: {
                    Text("Backup")
                } footer: {
                    Text("The file holds everything, photos included. Keep it somewhere private.")
                }
                Section {
                    NavigationLink {
                        DeleteAccountPage()
                    } label: {
                        Text("Delete account")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .frame(minHeight: 44)
                    }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $page) { page in
                switch page {
                case .invite: InvitePartner()
                case .member(let role): MemberPage(role: role)
                case .addChild: ChildPage(child: nil)
                case .child(let child): ChildPage(child: child)
                }
            }
            .task { await household.refresh(store) }
            .followsToday($today)
            .fileImporter(isPresented: $restoring, allowedContentTypes: [.json]) { result in
                do {
                    let children = store.children.count
                    let added = try restore(result.get())
                    let kids = store.children.count - children
                    let parts = [added == 0 ? nil : "\(added) \(added == 1 ? "house" : "houses")",
                                 kids == 0 ? nil : "\(kids) \(kids == 1 ? "child" : "children")"].compactMap { $0 }
                    notice = parts.isEmpty ? "Everything in that file is already on your map."
                                           : "Added " + parts.joined(separator: " and ") + "."
                } catch {
                    notice = "That file could not be read: \(error.localizedDescription)"
                }
            }
            .alert(Town.name, isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
                Button("OK") {}
            } message: {
                Text(notice ?? "")
            }
        }
    }

    private var address: String {
        guard let ours = store.household, ours.latitude != nil else { return "Not set yet" }
        return ours.address.isEmpty ? "Chosen on the map" : ours.address
    }

    private func member(_ role: Role) -> some View {
        Button { page = .member(role) } label: { row("person", household.title(role, store), role.title) }
    }

    private func row(_ icon: String, _ title: String, _ detail: String?) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Color.primary)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Color.secondary) }
            }
        } icon: {
            Image(systemName: icon).foregroundStyle(Paint.link)
        }
    }

    private var statusText: String {
        switch store.status {
        case .starting: return "Connecting…"
        case .offline: return "Offline. Changes are saved here and will send later."
        case .signedOut: return "Sign in to iCloud in Settings on this phone."
        case .waiting: return "Fetching the shared map…"
        case .missing: return "Your map isn't in iCloud anymore."
        case .stopped: return "This map is no longer shared with you. Your phone still has a copy."
        case .upToDate:
            guard let last = store.lastSync else { return "In step" }
            return "In step as of " + last.formatted(date: .omitted, time: .standard)
        case .problem(let text): return text
        }
    }

    private func makeBackup() {
        do {
            backup = try store.backupFile()
        } catch {
            notice = "The backup could not be made: \(error.localizedDescription)"
        }
    }

    private func restore(_ url: URL) throws -> Int {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        return try store.restore(Data(contentsOf: url))
    }
}

extension MapStore {
    /// Writes a backup where it can be sent or saved from.
    func backupFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(Town.name) backup.json")
        try backup().write(to: url, options: .atomic)
        return url
    }
}

/// Changes where the household lives. Either partner can. No house on the map is touched.
struct AddressPage: View {
    @Environment(MapStore.self) private var store
    @State private var text = ""
    @State private var looking = false
    @State private var saved = false
    @State private var found: HomeAddress?
    @State private var confirming = false
    @State private var problem: String?
    @FocusState private var typing: Bool

    private var clean: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var ready: Bool { !looking && !clean.isEmpty && clean != store.household?.address }

    var body: some View {
        Form {
            Section {
                TextField("12 Oak Street, or a zip code", text: $text, axis: .vertical)
                    .textContentType(.fullStreetAddress)
                    .autocorrectionDisabled()
                    .focused($typing)
                    .disabled(looking)
                    .accessibilityLabel("Home address")
                    .onChange(of: text) { _, now in
                        // Return looks the address up instead of adding a line.
                        if now.contains("\n") {
                            text = now.replacingOccurrences(of: "\n", with: " ")
                            find()
                        }
                        if now != store.household?.address { saved = false }
                    }
                if let problem { Text(problem).foregroundStyle(.secondary) }
                SaveButton(saved: saved, title: looking ? "Looking…" : "Save", enabled: ready, action: find)
            } footer: {
                Text("The map opens here, and the green house marks it. Your partner's phone follows. "
                     + "The houses you've labelled stay as they are.")
            }
        }
        .navigationTitle("Home address")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { text = store.household?.address ?? "" }
        .alert("Is this your home?", isPresented: $confirming, presenting: found) { place in
            Button("Yes") { save(place) }
            Button("No", role: .cancel) {}
        } message: { place in
            Text(place.full)
        }
    }

    private func find() {
        guard ready else { return }
        typing = false
        problem = nil
        looking = true
        Task {
            do {
                found = try await Finder.home(clean)
                confirming = true
            } catch {
                problem = error.localizedDescription + " Your address hasn't been changed."
            }
            looking = false
        }
    }

    private func save(_ place: HomeAddress) {
        store.placeHousehold(latitude: place.latitude, longitude: place.longitude, address: place.full)
        text = place.full
        saved = store.saveNow()
    }
}

/// Apple's own sheet for inviting people and managing who has access.
struct InvitationSheet: UIViewControllerRepresentable {
    let share: CKShare
    let failed: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(failed: failed) }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: share, container: ICloud.container)
        controller.availablePermissions = [.allowReadWrite, .allowPrivate]
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UICloudSharingController, context: Context) {}

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let failed: (String) -> Void
        init(failed: @escaping (String) -> Void) { self.failed = failed }

        func itemTitle(for csc: UICloudSharingController) -> String? { Town.name }

        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) {
            failed("The invitation could not be sent: \(error.localizedDescription)")
        }
    }
}
