import SwiftUI
import UIKit

/// Deletes everything the app keeps: iCloud first, then this phone.
@MainActor
@Observable
final class AccountDeletion {
    private(set) var working = false
    /// Why the last try didn't finish.
    private(set) var trouble: String?

    func delete(removingCalendar: Bool) {
        guard !working else { return }
        working = true
        trouble = nil
        // iOS gives a little extra time if the app is left while this runs.
        let extra = ExtraTime()
        extra.begin()
        Task {
            do {
                try await Shared.store.deleteFromICloud()
                await erasePhone(removingCalendar: removingCalendar)
            } catch {
                let why = (error as? CloudProblem ?? ICloud.explain(error)).localizedDescription
                // An answer this quick would get lost behind the question that is still closing.
                try? await Task.sleep(nanoseconds: 700_000_000)
                if Shared.store.isDeleting { trouble = why } else { Shared.store.notice = "Nothing was deleted. " + why }
            }
            working = false
            extra.end()
        }
    }

    /// For a map that is already gone from iCloud.
    func eraseOnly() {
        guard !working else { return }
        working = true
        Task {
            await erasePhone(removingCalendar: false)
            working = false
        }
    }

    private func erasePhone(removingCalendar: Bool) async {
        let calendarDone = await Shared.companion.forget(removingCalendar: removingCalendar)
        let files = FileManager.default
        for folder in [URL.cachesDirectory, files.temporaryDirectory] {
            for item in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where folder != URL.cachesDirectory || item.lastPathComponent.hasPrefix("aerial-") {
                try? files.removeItem(at: item)
            }
        }
        if let app = Bundle.main.bundleIdentifier { UserDefaults.standard.removePersistentDomain(forName: app) }
        Shared.household.forget()
        Shared.store.eraseThisPhone()
        if !calendarDone {
            Shared.store.notice = "Everything is deleted except the \(Town.name) birthdays calendar. "
                + "You can remove that in the Calendar app."
        }
    }
}

/// Says exactly what deleting does, before anything happens.
struct DeleteAccountPage: View {
    @Environment(MapStore.self) private var store
    @Environment(HouseholdMembers.self) private var household
    @Environment(Companion.self) private var companion
    @State private var backup: URL?
    @State private var removeCalendar = false
    @State private var sure = false
    @State private var notice: String?

    private var isHead: Bool { store.home == .mine }

    var body: some View {
        Form {
            Section("What gets deleted") {
                if isHead {
                    line("Your household's map in iCloud: every home, person, story and photo, your children, and your address")
                    if household.partner != nil {
                        line("Your partner's access. They keep the copy on their phone and can start their own household with it")
                    }
                } else {
                    line("Your place in this household. You'll need a new invitation to come back")
                    line("Any older map of your own in iCloud")
                }
                line("Everything \(Town.name) keeps on this phone, including its settings")
            }
            Section("What stays") {
                if !isHead { line("The household's map, including what you added to it. It belongs to the head of household") }
                line("Your contacts. None are deleted or changed")
                line("Backup files you saved somewhere else")
            }
            if companion.calendarOn {
                Section { Toggle("Remove the \(Town.name) birthdays calendar too", isOn: $removeCalendar) }
            }
            Section {
                if let backup {
                    ShareLink("Save or send the backup file", item: backup)
                } else {
                    Button("Save a backup first", action: makeBackup)
                }
            } footer: {
                Text("The file holds everything, photos included. Without it, nothing can be brought back.")
            }
            Section {
                Button("Delete account", role: .destructive) { sure = true }
                    .frame(maxWidth: .infinity)
            }
        }
        .navigationTitle("Delete account")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Delete your account?", isPresented: $sure) {
            Button("Delete everything", role: .destructive) {
                Shared.account.delete(removingCalendar: companion.calendarOn && removeCalendar)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(isHead ? "The map is deleted from iCloud and from this phone. This can't be undone."
                        : "You leave the household and everything is deleted from this phone. This can't be undone.")
        }
        .alert(Town.name, isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK") {}
        } message: {
            Text(notice ?? "")
        }
        .storeNotice(store)
    }

    private func line(_ text: String) -> some View { Text(text) }

    private func makeBackup() {
        do { backup = try store.backupFile() } catch {
            notice = "The backup could not be made: \(error.localizedDescription)"
        }
    }
}

/// Shown while the account is being deleted, and if that was interrupted.
struct DeletingAccount: View {
    @Environment(Companion.self) private var companion
    @State private var removeCalendar = false

    var body: some View {
        let account = Shared.account
        if account.working {
            ProgressView("Deleting your account…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
        } else {
            FrontPage(icon: "trash", title: "Your account isn't fully deleted yet",
                      detail: account.trouble ?? "Deleting stopped partway. Nothing syncs until you choose.") {
                if companion.calendarOn {
                    Toggle("Remove the \(Town.name) birthdays calendar too", isOn: $removeCalendar).padding(.vertical, 8)
                }
                BigButton(title: "Finish deleting", red: true) {
                    account.delete(removingCalendar: companion.calendarOn && removeCalendar)
                }
                BigButton(title: "Keep this phone's copy", main: true) { Shared.store.stopDeleting() }
            }
        }
    }
}

/// Shown when this person's own map is no longer in iCloud.
struct MapMissing: View {
    @Environment(MapStore.self) private var store
    @State private var sure = false

    var body: some View {
        let homes = store.houses.count
        FrontPage(icon: "icloud.slash", title: "Your map isn't in iCloud anymore",
                  detail: "It was deleted, perhaps on another phone that uses your Apple Account. "
                      + "This phone still has a copy with \(homes) \(homes == 1 ? "home" : "homes").") {
            BigButton(title: "Keep it and put it back in iCloud", main: true) { store.keepOwnCopy() }
            BigButton(title: "Erase it from this phone", red: true) { sure = true }
        }
        .storeNotice(store)
        .alert("Erase this phone's copy?", isPresented: $sure) {
            Button("Erase", role: .destructive) { Shared.account.eraseOnly() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It can't be brought back.")
        }
    }
}
