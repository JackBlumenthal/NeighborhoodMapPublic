import Foundation

// Checks that the app asks for news often while someone is making changes and
// rarely once things go quiet, and that a phone's houses follow it to a new iCloud. Uses a pretend server and shortened waits.

private final class PretendCloud: Cloud, @unchecked Sendable {
    private let lock = NSLock()
    private var asked = 0
    private var waiting: [Change] = []
    private var pushed = 0

    var pulls: Int { lock.withLock { asked } }
    var pushes: Int { lock.withLock { pushed } }
    func arrive(_ change: Change) { lock.withLock { waiting.append(change) } }

    func prepare() async throws {}
    func push(_ changes: [Change]) async throws { lock.withLock { pushed += changes.count } }
    func pull(since token: Data?) async throws -> Page {
        lock.withLock {
            asked += 1
            defer { waiting = [] }
            return Page(changes: waiting, token: Data([1]), more: false)
        }
    }
}

/// An iCloud with no map in it yet, which refuses a bookmark from another one.
private final class EmptyCloud: Cloud, @unchecked Sendable {
    private let lock = NSLock()
    private var made = false
    private var records: [String: [String: Wire]] = [:]

    var names: [String] {
        lock.withLock { records.values.compactMap { if case .text(let name)? = $0["name"] { name } else { nil } } }
    }

    func prepare() async throws { lock.withLock { made = true } }
    func push(_ changes: [Change]) async throws {
        try lock.withLock {
            guard made else { throw CloudProblem.noMap }
            for change in changes { records[change.id, default: [:]].merge(change.fields) { $1 } }
        }
    }
    func pull(since token: Data?) async throws -> Page {
        try lock.withLock {
            if let token, token != Data([9]) { throw CloudProblem.other("bookmark from another iCloud") }
            guard made else { throw CloudProblem.noMap }
            return Page(changes: records.map { Change(id: $0.key, fields: $0.value) }, token: Data([9]), more: false)
        }
    }
}

@main
@MainActor
struct SyncPace {
    static func pause(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1e9)) }

    static func expect(_ passed: Bool, _ what: String) {
        print(passed ? "ok    \(what)" : "FAIL  \(what)")
        if !passed { exit(1) }
    }

    static func main() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let cloud = PretendCloud()
        let store = MapStore(folder: folder, connect: { _ in cloud })
        // Busy: every 0.1 s. Quiet: every 3 s, after 1 s without changes.
        store.start(every: 0.1, whenQuiet: 3, quietAfter: 1)

        await pause(0.8)
        expect(cloud.pulls >= 4, "checks often right after opening (\(cloud.pulls))")

        await pause(1)
        var before = cloud.pulls
        await pause(1.5)
        expect(cloud.pulls - before <= 1, "slows down once quiet (\(cloud.pulls - before))")

        cloud.arrive(Change(id: "h", fields: [
            "type": .text("house"), "address": .text("1 Test St"), "created": .number(1)
        ]))
        await pause(3.3)
        expect(store.houses.count == 1, "the other phone's edit still arrives without an alert")

        await pause(1.5)
        before = cloud.pulls
        store.addHouse(latitude: 1, longitude: 1, names: "Sample")
        await pause(0.8)
        expect(cloud.pushes > 0, "an edit here is sent right away")
        expect(cloud.pulls - before >= 3, "speeds up again after an edit (\(cloud.pulls - before))")

        await store.pause()
        before = cloud.pulls
        await pause(3.5)
        expect(cloud.pulls == before, "stops when the app leaves the front")

        // The same phone moves from an Xcode build to TestFlight.
        let live = EmptyCloud()
        let moved = MapStore(folder: folder, server: "live", connect: { _ in live })
        await moved.sync()
        expect(moved.status == .upToDate, "syncs with the new iCloud (\(moved.status))")
        expect(moved.houses.count == 2, "keeps the houses on this phone")
        expect(live.names == ["Sample"], "copies them to the new iCloud (\(live.names))")
        try? FileManager.default.removeItem(at: folder)
    }
}
