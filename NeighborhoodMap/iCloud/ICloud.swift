import CloudKit
import Foundation

/// Carries changes to and from one shared map ("zone") in iCloud.
final class ICloud: Cloud, @unchecked Sendable {
    /// Support/NeighborhoodMap.entitlements builds the same name from the same place.
    static let containerID = "iCloud." + (Bundle.main.bundleIdentifier ?? "")
    static let zoneName = "NeighborhoodMap"
    private static let recordType = "Item"
    /// Which of Apple's two iCloud databases this build talks to.
    #if DEBUG
    static let server = "test"
    #else
    static let server = "live"
    #endif

    static var container: CKContainer { CKContainer(identifier: containerID) }

    private let database: CKDatabase
    private let zoneID: CKRecordZone.ID
    private let alertName: String

    init(_ home: Home) {
        switch home {
        case .mine:
            database = ICloud.container.privateCloudDatabase
            zoneID = CKRecordZone.ID(zoneName: ICloud.zoneName, ownerName: CKCurrentUserDefaultName)
            alertName = "private-changes"
        case .joined(let zone, let owner):
            database = ICloud.container.sharedCloudDatabase
            zoneID = CKRecordZone.ID(zoneName: zone, ownerName: owner)
            alertName = "shared-changes"
        }
    }

    // MARK: Cloud

    func prepare() async throws {
        do {
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
        } catch {
            throw ICloud.explain(error)
        }
    }

    func push(_ changes: [Change]) async throws {
        var files: [URL] = []
        defer { for file in files { try? FileManager.default.removeItem(at: file) } }

        var records: [CKRecord] = []
        for change in changes {
            let id = CKRecord.ID(recordName: change.id, zoneID: zoneID)
            let record = CKRecord(recordType: ICloud.recordType, recordID: id)
            for (field, value) in change.fields {
                switch value {
                case .text(let text): record[field] = text
                case .number(let number): record[field] = number
                case .data(let data):
                    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    try data.write(to: file)
                    files.append(file)
                    record[field] = CKAsset(fileURL: file)
                }
            }
            records.append(record)
        }

        let operation = CKModifyRecordsOperation(recordsToSave: records, recordIDsToDelete: nil)
        // Send only the fields that changed, and don't refuse when the other phone changed something else.
        operation.savePolicy = .changedKeys
        operation.isAtomic = true
        operation.configuration = ICloud.promptly()
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            operation.modifyRecordsResultBlock = { result in
                switch result {
                case .success: done.resume()
                case .failure(let error): done.resume(throwing: ICloud.explain(error))
                }
            }
            database.add(operation)
        }
    }

    func pull(since token: Data?) async throws -> Page {
        let options = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
        options.previousServerChangeToken = try token.flatMap {
            try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0)
        }
        options.resultsLimit = 100
        let operation = CKFetchRecordZoneChangesOperation(
            recordZoneIDs: [zoneID], configurationsByRecordZoneID: [zoneID: options])
        operation.fetchAllChanges = false
        operation.configuration = ICloud.promptly()

        let news = News()
        operation.recordWasChangedBlock = { _, result in
            switch result {
            case .success(let record):
                if record.recordType == ICloud.recordType { news.add(ICloud.read(record)) }
            case .failure(let error): news.fail(error)
            }
        }
        operation.recordZoneFetchResultBlock = { _, result in
            switch result {
            case .success(let end):
                do {
                    let saved = try NSKeyedArchiver.archivedData(
                        withRootObject: end.serverChangeToken, requiringSecureCoding: true)
                    news.finish(token: saved, more: end.moreComing)
                } catch {
                    news.fail(error)
                }
            case .failure(let error): news.fail(error)
            }
        }
        return try await withCheckedThrowingContinuation { (done: CheckedContinuation<Page, Error>) in
            operation.fetchRecordZoneChangesResultBlock = { result in
                if case .failure(let error) = result { news.fail(error) }
                if let error = news.error {
                    done.resume(throwing: ICloud.explain(error))
                } else {
                    done.resume(returning: Page(changes: news.changes, token: news.token ?? token, more: news.more))
                }
            }
            database.add(operation)
        }
    }

    /// Runs right away instead of waiting for a convenient moment, and gives up rather than hanging.
    private static func promptly() -> CKOperation.Configuration {
        let configuration = CKOperation.Configuration()
        configuration.qualityOfService = .userInitiated
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 120
        return configuration
    }

    /// Collects one page. CloudKit calls back on one queue at a time.
    private final class News: @unchecked Sendable {
        private(set) var changes: [Change] = []
        private(set) var token: Data?
        private(set) var more = false
        private(set) var error: Error?
        func add(_ change: Change) { changes.append(change) }
        func fail(_ problem: Error) { if error == nil { error = problem } }
        func finish(token: Data, more: Bool) {
            self.token = token
            self.more = more
        }
    }

    private static func read(_ record: CKRecord) -> Change {
        var fields: [String: Wire] = [:]
        for key in record.allKeys() {
            if let text = record[key] as? String {
                fields[key] = .text(text)
            } else if let asset = record[key] as? CKAsset {
                if let url = asset.fileURL, let data = try? Data(contentsOf: url) { fields[key] = .data(data) }
            } else if let number = record[key] as? Double {
                fields[key] = .number(number)
            }
        }
        return Change(id: record.recordID.recordName, fields: fields)
    }

    static func explain(_ error: Error) -> CloudProblem {
        if let known = error as? CloudProblem { return known }
        guard let cloud = error as? CKError else { return .other(error.localizedDescription) }
        switch cloud.code {
        case .partialFailure:
            let inside = (cloud.partialErrorsByItemID ?? [:]).values.first {
                ($0 as? CKError)?.code != .batchRequestFailed
            }
            return inside.map { explain($0) } ?? .other(cloud.localizedDescription)
        case .networkUnavailable, .networkFailure: return .offline
        case .serviceUnavailable, .requestRateLimited, .zoneBusy: return .busy(seconds: cloud.retryAfterSeconds ?? 3)
        case .notAuthenticated, .accountTemporarilyUnavailable: return .signedOut
        case .changeTokenExpired: return .expired
        case .zoneNotFound, .userDeletedZone: return .noMap
        case .quotaExceeded: return .full
        case .permissionFailure: return .readOnly
        default: return .other(cloud.localizedDescription)
        }
    }

    #if DEBUG
    /// Teaches iCloud every kind of data the app stores, so the full list can be deployed to
    /// Production before a TestFlight build. Only for test builds, started with `--prepare-icloud`.
    /// It works in a scratch zone and removes it afterwards, so the real map isn't touched.
    static func teachSchema() async throws {
        let database = container.privateCloudDatabase
        let zone = CKRecordZone(zoneName: "NeighborhoodMap-setup")
        _ = try await database.save(zone)
        do {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try Data([0]).write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }

            let record = CKRecord(recordType: recordType, recordID: CKRecord.ID(recordName: "setup", zoneID: zone.zoneID))
            for field in Field.allCases {
                switch field {
                case .type, .house, .address, .name, .kind, .phone, .birthday, .note, .text:
                    record[field.rawValue] = "setup"
                case .gone, .created, .latitude, .longitude, .color:
                    record[field.rawValue] = 0.5
                case .image, .thumbnail:
                    record[field.rawValue] = CKAsset(fileURL: file)
                }
            }
            _ = try await database.save(record)
            let share = CKShare(recordZoneID: zone.zoneID)
            share[CKShare.SystemFieldKey.title] = Town.name as CKRecordValue
            share.publicPermission = .none
            _ = try await database.save(share)
        } catch {
            _ = try? await database.deleteRecordZone(withID: zone.zoneID)
            throw error
        }
        _ = try await database.deleteRecordZone(withID: zone.zoneID)
    }
    #endif

    // MARK: Push alerts and invitations

    /// Asks Apple to nudge this phone when the other one changes something.
    func askForAlerts() async {
        let subscription = CKDatabaseSubscription(subscriptionID: alertName)
        let info = CKSubscription.NotificationInfo()
        info.shouldSendContentAvailable = true
        subscription.notificationInfo = info
        // If this fails, the regular check still keeps the phones in step.
        _ = try? await database.save(subscription)
    }

    /// The invitation to this map, made the first time it is asked for.
    func invitation() async throws -> CKShare {
        do {
            _ = try await database.save(CKRecordZone(zoneID: zoneID))
            let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
            do {
                if let share = try await database.record(for: id) as? CKShare { return share }
            } catch let error as CKError where error.code == .unknownItem {
                // Not shared yet.
            }
            let share = CKShare(recordZoneID: zoneID)
            share[CKShare.SystemFieldKey.title] = Town.name as CKRecordValue
            share.publicPermission = .none
            let saved = try await database.save(share)
            return (saved as? CKShare) ?? share
        } catch {
            throw ICloud.explain(error)
        }
    }

    /// Who is on this map. A map that was never shared has only its owner.
    func membership() async throws -> Membership {
        guard let share = try await existingShare() else {
            return Membership(members: [Member(id: "me", role: .head, name: "", isMe: true, joined: true)])
        }
        let me = share.currentUserParticipant
        return Membership(
            members: share.participants.filter { $0.acceptanceStatus != .removed }.map { person in
                Member(id: person.participantID, role: person.role == .owner ? .head : .partner,
                       name: ICloud.name(of: person), isMe: person == me,
                       joined: person.role == .owner || person.acceptanceStatus == .accepted)
            }.sorted { $0.joined && !$1.joined },
            invitation: share.url)
    }

    /// Takes back every invitation but one, keeping someone who has already joined.
    func removeExtraPartners() async throws -> Int {
        guard let share = try await existingShare() else { return 0 }
        let partners = ICloud.partners(on: share).sorted {
            $0.acceptanceStatus == .accepted && $1.acceptanceStatus != .accepted
        }
        return try await remove(Array(partners.dropFirst()), from: share)
    }

    /// Taking back an invitation leaves alone someone who accepted it a moment ago.
    func removePartners(onlyInvited: Bool) async throws {
        guard let share = try await existingShare() else { return }
        let people = ICloud.partners(on: share).filter { !onlyInvited || $0.acceptanceStatus != .accepted }
        _ = try await remove(people, from: share)
    }

    /// Deleting the invitation from the partner's side takes only them off the map.
    func leave() async throws {
        do {
            let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
            _ = try await database.configuredWith(configuration: ICloud.promptly()) { try await $0.deleteRecord(withID: id) }
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            // The head has already ended it, so there is nothing left to leave.
        } catch {
            throw ICloud.explain(error)
        }
    }

    /// Deletes the whole map from this person's iCloud. Anyone who shared it loses access.
    func deleteMap() async throws {
        do {
            _ = try await database.configuredWith(configuration: ICloud.promptly()) { [zoneID] in
                try await $0.deleteRecordZone(withID: zoneID)
            }
        } catch {
            let problem = ICloud.explain(error)
            if problem != .noMap { throw problem }
        }
    }

    private static func partners(on share: CKShare) -> [CKShare.Participant] {
        share.participants.filter { $0.role != .owner && $0.acceptanceStatus != .removed }
    }

    private func remove(_ people: [CKShare.Participant], from share: CKShare) async throws -> Int {
        guard !people.isEmpty else { return 0 }
        for person in people { share.removeParticipant(person) }
        do {
            _ = try await database.save(share)
        } catch {
            throw ICloud.explain(error)
        }
        return people.count
    }

    private func existingShare() async throws -> CKShare? {
        do {
            let id = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: zoneID)
            return try await database.record(for: id) as? CKShare
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        } catch {
            throw ICloud.explain(error)
        }
    }

    private static func name(of person: CKShare.Participant) -> String {
        if let parts = person.userIdentity.nameComponents {
            let name = PersonNameComponentsFormatter.localizedString(from: parts, style: .default)
            if !name.isEmpty { return name }
        }
        let contact = person.userIdentity.lookupInfo
        return contact?.emailAddress ?? contact?.phoneNumber ?? ""
    }

    /// Accepts an invitation and says which map it leads to.
    static func accept(_ metadata: CKShare.Metadata) async throws -> Home? {
        guard metadata.participantRole != .owner else { return nil }
        if metadata.participantStatus != .accepted {
            _ = try await CKContainer(identifier: metadata.containerIdentifier).accept(metadata)
        }
        let zone = metadata.share.recordID.zoneID
        return .joined(zone: zone.zoneName, owner: zone.ownerName)
    }
}

extension CloudProblem: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .offline: return "This phone is offline. Try again when it has a connection."
        case .signedOut: return "Sign in to iCloud in Settings on this phone, then try again."
        case .busy: return "iCloud is busy. Try again in a moment."
        case .full: return "Your iCloud storage is full."
        case .readOnly: return "You don't have permission to change this map."
        case .noMap, .expired: return "The map isn't in iCloud yet. Try again in a moment."
        case .other(let text): return text
        }
    }
}
