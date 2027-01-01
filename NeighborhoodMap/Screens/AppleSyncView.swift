import SwiftUI
import UIKit

/// The two optional switches. Each phone has its own.
struct AppleSync: View {
    @Environment(Companion.self) private var companion
    @Environment(\.openURL) private var openURL
    @State private var working = false
    @State private var askRemove = false

    var body: some View {
        Section {
            Toggle("Sync with Contacts", isOn: contacts)
            if companion.contactsOn, companion.someContactsOnly {
                Button("Allow all contacts in Settings", action: openSettings)
            }
        } header: {
            Text("Apple apps, optional")
        } footer: {
            Text("Keeps names, phone numbers and birthdays the same in both places. "
                 + "Anyone with a phone number gets a contact. Changes you make in Contacts "
                 + "show on the shared map, so the other phone sees them too. No contact is ever deleted.")
        }
        .disabled(working)

        Section {
            Toggle("Sync birthdays with Calendar", isOn: calendar)
                .confirmationDialog("Turn off birthday sync?", isPresented: $askRemove, titleVisibility: .visible) {
                    Button("Keep the calendar") { change { await companion.setCalendar(false) } }
                    Button("Remove the calendar", role: .destructive) {
                        change { await companion.setCalendar(false, removing: true) }
                    }
                } message: {
                    Text("The birthdays stay on your map either way.")
                }
                .alert("\(Town.name) can't see your \(companion.needsSettings?.rawValue ?? "")", isPresented: refused) {
                    Button("Open Settings", action: openSettings)
                    Button("Not now") {}
                } message: {
                    Text("Turn on full access for \(Town.name) in Settings, then try the switch again.")
                }
                .alert(Town.name, isPresented: Binding(
                    get: { companion.notice != nil },
                    set: { if !$0 { companion.notice = nil } }
                )) {
                    Button("OK") {}
                } message: {
                    Text(companion.notice ?? "")
                }
            if let trouble = companion.trouble {
                Label(trouble, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
        } footer: {
            Text("Adds a calendar called \(Town.name) birthdays. Move a birthday there and the map follows. "
                 + "People synced with Contacts are left out, because Apple's own Birthdays calendar already shows them.")
        }
        .disabled(working)
    }

    private var contacts: Binding<Bool> {
        Binding(get: { companion.contactsOn }, set: { on in change { await companion.setContacts(on) } })
    }

    private var calendar: Binding<Bool> {
        Binding(get: { companion.calendarOn }, set: { on in
            if on { change { await companion.setCalendar(true) } } else { askRemove = true }
        })
    }

    private var refused: Binding<Bool> {
        Binding(get: { companion.needsSettings != nil }, set: { if !$0 { companion.needsSettings = nil } })
    }

    private func change(_ work: @escaping @MainActor () async -> Void) {
        working = true
        Task {
            await work()
            working = false
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
    }
}

/// The same choices for one person. Shows only when a switch is on.
struct PersonSync: View {
    @Environment(Companion.self) private var companion
    let person: Person

    private var inContacts: Bool { companion.links[person.id]?.off != true }
    private var inCalendar: Bool { companion.days[person.id]?.off != true }

    var body: some View {
        if companion.contactsOn, person.kind != .pet {
            Section {
                Toggle("Keep in Contacts", isOn: Binding(
                    get: { inContacts },
                    set: { companion.keepInContacts(person.id, $0) }
                ))
                if inContacts, !companion.isLinked(person.id) {
                    Button("Match to someone in Contacts") {
                        ContactChooser.shared.show { id, _ in companion.link(person.id, to: id) }
                    }
                }
            } footer: {
                Text(contactNote)
            }
        }
        if companion.calendarOn, person.birthday?.date != nil {
            Section {
                if companion.isShownByContacts(person.id) {
                    Label("In Apple's Birthdays calendar", systemImage: "calendar")
                } else {
                    Toggle("Keep birthday in Calendar", isOn: Binding(
                        get: { inCalendar },
                        set: { companion.keepInCalendar(person.id, $0) }
                    ))
                }
            }
        }
    }

    private var contactNote: String {
        if !inContacts { return "Changes here and in Contacts stay separate." }
        if companion.isLinked(person.id) { return "In step with Contacts." }
        return "Add a phone number and they'll get a contact, or match them to one you have."
    }
}
