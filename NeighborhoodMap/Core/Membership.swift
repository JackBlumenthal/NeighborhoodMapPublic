import Foundation

/// The head of household keeps the map in their own iCloud. The partner joins it.
enum Role: String, Codable, Sendable {
    case head, partner

    var title: String {
        switch self {
        case .head: return "Head of household"
        case .partner: return "Spouse/partner"
        }
    }
}

struct Member: Codable, Equatable, Identifiable, Sendable {
    var id: String
    var role: Role
    var name: String
    var isMe: Bool
    /// False while an invitation is waiting for an answer.
    var joined: Bool
}

/// Who is on the map, as iCloud last told it.
struct Membership: Codable, Equatable, Sendable {
    var members: [Member] = []
    var invitation: URL?
}

/// What to ask before an invitation is accepted. Joining adds this phone's houses to the other
/// household's map, so nobody should do it by tapping a link.
struct JoinQuestion: Equatable {
    var title: String
    var message: String
    var button: String

    /// Nil when there is nothing to ask about: a new phone, or a map it is already on.
    init?(from owner: String, homes: Int, children: Int = 0, hasHousehold: Bool, alreadyOn: Bool) {
        guard hasHousehold, !alreadyOn else { return nil }
        let them = owner.isEmpty ? "the person who invited you" : owner
        title = owner.isEmpty ? "Join this household?" : "Join \(owner)'s household?"
        var text = "A household is for two people, you and your spouse or partner. "
        if homes > 0 {
            let yours = homes == 1 ? "The home on this phone, with its" : "The \(homes) homes on this phone, with their"
            let kids = children == 0 ? "" : children == 1 ? ", and the child you added" : ", and the children you added"
            text += "\(yours) people, stories and photos\(kids), will be added to that map, and \(them) will see everything. "
        } else if children > 0 {
            text += "The \(children == 1 ? "child" : "children") you added will show there too, and \(them) will see everything. "
        }
        text += "This phone will then show that map instead of the one it has now."
        message = text
        button = homes == 0 ? "Join" : homes == 1 ? "Join and add my home" : "Join and add my \(homes) homes"
    }
}
