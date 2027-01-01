import Foundation
import Observation

/// Keeps track of who shares this map. The last answer is remembered, so it shows offline too.
@MainActor
@Observable
final class HouseholdMembers {
    private(set) var membership = Membership()
    @ObservationIgnored private var askedFor: Home?
    /// Goes up when everything is forgotten, so an answer still on its way isn't kept.
    @ObservationIgnored private var times = 0
    private static let key = "membership"

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.key),
           let known = try? JSONDecoder().decode(Membership.self, from: data) { membership = known }
    }

    var head: Member? { membership.members.first { $0.role == .head } }
    var partner: Member? { membership.members.first { $0.role == .partner } }

    /// An invitation is out and nobody has accepted it yet.
    var isWaiting: Bool { partner?.joined == false }

    /// Only the head can invite, and only while there is no partner.
    func canInvite(_ store: MapStore) -> Bool { store.home == .mine && partner?.joined != true }

    func isMe(_ role: Role, _ store: MapStore) -> Bool { (store.home == .mine) == (role == .head) }

    /// The name iCloud gives, if it gives one.
    func name(_ role: Role) -> String { (role == .head ? head : partner)?.name ?? "" }

    func title(_ role: Role, _ store: MapStore) -> String {
        let me = isMe(role, store)
        let known = name(role)
        if known.isEmpty { return me ? "You" : "Your partner" }
        return me ? known + " (you)" : known
    }

    /// Asks iCloud who is on the map. Keeps the last answer if there is no connection.
    func refresh(_ store: MapStore) async {
        guard let cloud = store.cloud as? ICloud else { return }
        let home = store.home
        // After changing maps, the people from the old one no longer apply.
        if let askedFor, askedFor != home { keep(Membership()) }
        askedFor = home
        let now = times
        guard let fresh = try? await cloud.membership(), store.home == home, now == times else { return }
        keep(fresh)
    }

    /// A map is for one couple. Apple's sheet allows more invitations, so extras are taken back.
    /// Returns how many were.
    func keepOnePartner(_ store: MapStore) async throws -> Int {
        guard store.home == .mine, let cloud = store.cloud as? ICloud else { return 0 }
        let extras = try await cloud.removeExtraPartners()
        await refresh(store)
        return extras
    }

    func removePartner(_ store: MapStore, onlyInvited: Bool = false) async throws {
        guard store.home == .mine, let cloud = store.cloud as? ICloud else { return }
        try await cloud.removePartners(onlyInvited: onlyInvited)
        await refresh(store)
    }

    /// The partner's own way out. Anything not sent yet goes first.
    func leave(_ store: MapStore) async throws {
        guard store.home != .mine, let cloud = store.cloud as? ICloud else { return }
        await store.sendEverything()
        try await cloud.leave()
        store.sharingEnded()
        keep(Membership())
    }

    /// The saved answer is erased with the rest of the app's settings.
    func forget() {
        times += 1
        membership = Membership()
        askedFor = nil
    }

    private func keep(_ next: Membership) {
        guard next != membership else { return }
        membership = next
        UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: Self.key)
    }
}
