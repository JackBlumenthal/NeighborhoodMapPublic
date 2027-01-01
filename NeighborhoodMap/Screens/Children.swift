import SwiftUI

extension View {
    /// Keeps a page's idea of today right when the day or the time zone changes while it is open.
    func followsToday(_ today: Binding<Date>) -> some View {
        onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            today.wrappedValue = Date()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            today.wrappedValue = Date()
        }
    }
}

/// Adds or changes a child of the household. Children have no account, so nobody is invited.
struct ChildPage: View {
    /// Nil to add one.
    let child: Person?

    @Environment(MapStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var born: Date?
    @State private var saved = false
    @State private var sure = false
    @State private var gone = false
    @FocusState private var typing: Bool

    private var birthday: Birthday? { born.map { Birthday(date: $0, keepYear: true, calendar: Birthday.western()) } }

    private var ready: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, let birthday else { return false }
        return child == nil || name != child?.name || birthday != child?.birthday
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") {
                    TextField("Name", text: $name)
                        .autocorrectionDisabled()
                        .focused($typing)
                        .submitLabel(.done)
                }
                .disabled(saved)
                Section {
                    if born != nil {
                        DatePicker("Date of birth", selection: Binding(get: { born ?? Date() }, set: { born = $0 }),
                                   in: ...Date(), displayedComponents: .date)
                            .datePickerStyle(.wheel)
                            .labelsHidden()
                            .frame(maxWidth: .infinity)
                        Text(birthday?.age(on: Date()) ?? "")
                    } else {
                        Button("Choose date of birth") {
                            typing = false
                            born = Date()
                        }
                        .foregroundStyle(Paint.link)
                    }
                } header: {
                    Text("Date of birth")
                } footer: {
                    Text("The age updates by itself.")
                }
                .disabled(saved)
                Section {
                    SaveButton(saved: saved, enabled: ready, action: save)
                } footer: {
                    Text("Children don't need an account or an invitation. Only your household sees this.")
                }
                if child != nil {
                    Section {
                        Button("Remove child", role: .destructive) { sure = true }
                    }
                    .disabled(saved)
                }
            }
            .navigationTitle(child == nil ? "Add a child" : "Child")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .alert("Remove \(shownName)?", isPresented: $sure) {
                Button("Remove", role: .destructive, action: remove)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("They're removed from your household on both phones.")
            }
            .alert(Town.name, isPresented: $gone) {
                Button("OK") { dismiss() }
            } message: {
                Text("This child was already removed on the other phone.")
            }
        }
        .onAppear {
            guard let child else { return }
            name = child.name
            born = child.birthday?.pickerDate(calendar: Birthday.western())
        }
    }

    private var shownName: String { child.map { $0.name.isEmpty ? "this child" : $0.name } ?? "" }

    private func save() {
        guard ready, let birthday else { return }
        typing = false
        if let child {
            // Sends only what was changed here, so the other phone's edit to the rest survives.
            guard store.changeChild(child.id, name: name == child.name ? nil : name,
                                    born: birthday == child.birthday ? nil : birthday) else {
                gone = true
                return
            }
        } else {
            store.addChild(name, born: birthday)
        }
        saved = store.saveNow()
        guard saved else { return }
        Task {
            try? await Task.sleep(nanoseconds: SaveButton.pause)
            dismiss()
        }
    }

    private func remove() {
        if let child { store.remove(child.id) }
        dismiss()
    }
}
