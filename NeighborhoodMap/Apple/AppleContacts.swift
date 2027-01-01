import Contacts
import ContactsUI
import Foundation
import UIKit

/// Reads and changes the phone's own contacts. It never deletes one.
actor AppleContacts: ContactBook {
    private let store = CNContactStore()

    private static let keys: [CNKeyDescriptor] = [
        CNContactFormatter.descriptorForRequiredKeys(for: .fullName),
        CNContactGivenNameKey as CNKeyDescriptor,
        CNContactFamilyNameKey as CNKeyDescriptor,
        CNContactPhoneNumbersKey as CNKeyDescriptor,
        CNContactBirthdayKey as CNKeyDescriptor,
        CNContactPostalAddressesKey as CNKeyDescriptor
    ]

    private var access: Access {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .authorized { return .yes }
        if #available(iOS 18.0, *), status == .limited { return .some }
        return .no
    }

    func askAccess() async -> Access {
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await store.requestAccess(for: .contacts)
        }
        return access
    }

    func read(_ ids: [String]) async throws -> ContactPage {
        guard access != .no else { throw AppleProblem.noAccess }
        var page = ContactPage(partial: access == .some)
        for id in ids {
            do {
                page.found[id] = Self.entry(try store.unifiedContact(withIdentifier: id, keysToFetch: Self.keys))
            } catch let error as CNError where error.code == .recordDoesNotExist {
                continue
            }
        }
        return page
    }

    func search(name: String, phone: String) async throws -> [(id: String, entry: ContactEntry)] {
        guard access != .no else { throw AppleProblem.noAccess }
        var found: [String: ContactEntry] = [:]
        let searches = [
            CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: phone)),
            CNContact.predicateForContacts(matchingName: name)
        ]
        for search in searches {
            for contact in try store.unifiedContacts(matching: search, keysToFetch: Self.keys) {
                found[contact.identifier] = Self.entry(contact)
            }
        }
        return found.sorted { $0.key < $1.key }.map { (id: $0.key, entry: $0.value) }
    }

    func add(_ card: Card, street: String) async throws -> String {
        guard access != .no else { throw AppleProblem.noAccess }
        let contact = CNMutableContact()
        Self.write(name: card.name, to: contact)
        contact.phoneNumbers = [
            CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: card.phone))
        ]
        contact.birthday = Self.date(card.birthday)
        if !street.isEmpty {
            let address = CNMutablePostalAddress()
            address.street = street
            contact.postalAddresses = [CNLabeledValue(label: CNLabelHome, value: address)]
        }
        let request = CNSaveRequest()
        request.add(contact, toContainerWithIdentifier: nil)
        try store.execute(request)
        return contact.identifier
    }

    func change(_ id: String, to parts: [Part: String], replacing oldPhone: String) async throws -> ContactEntry {
        guard access != .no else { throw AppleProblem.noAccess }
        let current = try store.unifiedContact(withIdentifier: id, keysToFetch: Self.keys)
        guard let contact = current.mutableCopy() as? CNMutableContact else { return Self.entry(current) }

        if let name = parts[.name] { Self.write(name: name, to: contact) }
        if let birthday = parts[.birthday], let date = Self.date(birthday) { contact.birthday = date }
        if let phone = parts[.phone],
           !contact.phoneNumbers.contains(where: { Merge.same(.phone, $0.value.stringValue, phone) }) {
            let number = CNPhoneNumber(stringValue: phone)
            var numbers = contact.phoneNumbers
            // Replace only the number that was in step before. Any others stay as they are.
            if let index = numbers.firstIndex(where: { Merge.same(.phone, $0.value.stringValue, oldPhone) }) {
                numbers[index] = CNLabeledValue(label: numbers[index].label, value: number)
            } else {
                numbers.insert(CNLabeledValue(label: CNLabelPhoneNumberMobile, value: number), at: 0)
            }
            contact.phoneNumbers = numbers
        }
        let request = CNSaveRequest()
        request.update(contact)
        try store.execute(request)
        return Self.entry(try store.unifiedContact(withIdentifier: id, keysToFetch: Self.keys))
    }

    static func entry(_ contact: CNContact) -> ContactEntry {
        let mobile = [CNLabelPhoneNumberMobile, CNLabelPhoneNumberiPhone]
        let numbers = contact.isKeyAvailable(CNContactPhoneNumbersKey) ? contact.phoneNumbers : []
        let first = numbers.filter { mobile.contains($0.label ?? "") }
        let rest = numbers.filter { !mobile.contains($0.label ?? "") }

        var birthday = ""
        if contact.isKeyAvailable(CNContactBirthdayKey), let date = contact.birthday,
           let month = date.month, let day = date.day, (1...12).contains(month), (1...31).contains(day) {
            // Some address books store "no year" as a year long ago.
            let year = date.year.flatMap { (1800...2200).contains($0) ? $0 : nil }
            birthday = Birthday(year: year, month: month, day: day).text
        }
        let addresses = contact.isKeyAvailable(CNContactPostalAddressesKey) ? contact.postalAddresses : []
        return ContactEntry(
            name: CNContactFormatter.string(from: contact, style: .fullName) ?? "",
            phones: (first + rest).map { $0.value.stringValue },
            birthday: birthday,
            streets: addresses.map { $0.value.street }
        )
    }

    /// "Mary Ann Smith" is given name "Mary Ann", family name "Smith".
    /// A single name leaves the family name alone.
    private static func write(name: String, to contact: CNMutableContact) {
        let words = name.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let last = words.last else { return }
        if words.count == 1 {
            contact.givenName = last
        } else {
            contact.givenName = words.dropLast().joined(separator: " ")
            contact.familyName = last
        }
    }

    private static func date(_ text: String) -> DateComponents? {
        guard let birthday = Birthday(text), let known = birthday.date else { return nil }
        var date = DateComponents()
        date.calendar = Calendar(identifier: .gregorian)
        date.year = birthday.year
        date.month = known.month
        date.day = known.day
        return date
    }
}

/// Apple's own contact list, for picking one person. It needs no permission,
/// and the app only ever sees the contact you tap.
@MainActor
final class ContactChooser: NSObject, CNContactPickerDelegate {
    static let shared = ContactChooser()
    private var chosen: ((String, ContactEntry) -> Void)?

    func show(_ chosen: @escaping (String, ContactEntry) -> Void) {
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
        guard var top = windows.first(where: { $0.isKeyWindow })?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        self.chosen = chosen
        let picker = CNContactPickerViewController()
        picker.delegate = self
        top.present(picker, animated: true)
    }

    nonisolated func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
        let id = contact.identifier
        let entry = AppleContacts.entry(contact)
        Task { @MainActor in
            self.chosen?(id, entry)
            self.chosen = nil
        }
    }
}
