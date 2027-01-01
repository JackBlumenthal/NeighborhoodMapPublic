import CloudKit
import Contacts
import EventKit
import SwiftUI
import UIKit

@MainActor
enum Shared {
    private static let folder = URL.applicationSupportDirectory.appendingPathComponent("NeighborhoodMap", isDirectory: true)
    static let store = MapStore(folder: folder, server: ICloud.server, connect: { ICloud($0) })
    static let household = HouseholdMembers()
    static let companion = Companion(folder: folder, store: store, book: AppleContacts(), calendar: AppleCalendar())

    static let account = AccountDeletion()

    /// The question about an invitation, while it is on the screen.
    private static weak var question: UIAlertController?

    /// Someone tapped an invitation. Nothing is accepted until they agree to what it does.
    static func invited(_ metadata: CKShare.Metadata) {
        guard !store.isDeleting else {
            store.notice = "Finish deleting your account first, then tap the invitation again."
            return
        }
        let zone = metadata.share.recordID.zoneID
        let ask = JoinQuestion(
            from: metadata.ownerIdentity.nameComponents.map {
                PersonNameComponentsFormatter.localizedString(from: $0, style: .default)
            } ?? "",
            homes: store.houses.count, children: store.children.count, hasHousehold: store.hasHousehold,
            alreadyOn: store.home == .joined(zone: zone.zoneName, owner: zone.ownerName))
        guard let ask, metadata.participantRole != .owner else { return join(metadata) }
        Task { await show(ask) { join(metadata) } }
    }

    /// Shown with UIKit, because it has to appear above whatever page or sheet is open.
    static func show(_ ask: JoinQuestion, agreed: @escaping () -> Void) async {
        var page = frontPage
        while page == nil {
            // The app may still be opening.
            try? await Task.sleep(nanoseconds: 200_000_000)
            page = frontPage
        }
        guard question == nil else { return }
        let alert = UIAlertController(title: ask.title, message: ask.message, preferredStyle: .alert)
        let cancel = UIAlertAction(title: "Cancel", style: .cancel)
        alert.addAction(cancel)
        alert.addAction(UIAlertAction(title: ask.button, style: .default) { _ in agreed() })
        alert.preferredAction = cancel
        question = alert
        page?.present(alert, animated: true)
    }

    private static var frontPage: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var page = scenes.first { $0.activationState == .foregroundActive }?.keyWindow?.rootViewController
        while let next = page?.presentedViewController { page = next }
        guard let page, !page.isBeingPresented, !page.isBeingDismissed else { return nil }
        return page
    }

    private static func join(_ metadata: CKShare.Metadata) {
        Task {
            do {
                guard case .joined(let zone, let owner)? = try await ICloud.accept(metadata) else {
                    store.notice = "This is your own map. Send the invitation to the other phone."
                    return
                }
                store.join(zone: zone, owner: owner)
                await (store.cloud as? ICloud)?.askForAlerts()
                await store.sync()
            } catch {
                store.notice = "The invitation could not be opened: \(ICloud.explain(error).localizedDescription)"
            }
        }
    }
}

@main
struct NeighborhoodMapApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootScreen()
                .environment(Shared.store)
                .environment(Shared.household)
                .environment(Shared.companion)
                .onChange(of: Shared.store.houses) { _, _ in Shared.companion.soon() }
                .task { await follow(.CNContactStoreDidChange) }
                .task { await follow(.EKEventStoreChanged) }
                .tint(Paint.link)
        }
        .onChange(of: phase, initial: true) { _, now in
            switch now {
            case .active:
                Shared.store.start()
                Shared.companion.soon()
            case .background: finishUp()
            default: Shared.store.saveNow()
            }
        }
    }

    /// Notices edits made in the Contacts and Calendar apps.
    private func follow(_ change: Notification.Name) async {
        for await _ in NotificationCenter.default.notifications(named: change) { Shared.companion.soon() }
    }

    /// Asks iOS for a few extra seconds, so an edit made just before leaving still goes out.
    private func finishUp() {
        let extra = ExtraTime()
        extra.begin()
        Task {
            await Shared.store.pause()
            extra.end()
        }
    }
}

@MainActor
final class ExtraTime {
    private var id = UIBackgroundTaskIdentifier.invalid

    func begin() {
        id = UIApplication.shared.beginBackgroundTask { [weak self] in
            Task { @MainActor in self?.end() }
        }
    }

    func end() {
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
        id = .invalid
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        application.registerForRemoteNotifications()
        Task { await (Shared.store.cloud as? ICloud)?.askForAlerts() }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--prepare-icloud") {
            Task {
                do {
                    try await ICloud.teachSchema()
                    print("ICLOUD-SETUP: done")
                } catch {
                    print("ICLOUD-SETUP: failed: \(error)")
                }
            }
        }
        #endif
        return true
    }

    /// The other phone changed something.
    func application(_ application: UIApplication,
                     didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler done: @escaping (UIBackgroundFetchResult) -> Void) {
        Task {
            await Shared.store.sync()
            await Shared.companion.run()
            Shared.store.saveNow()
            done(.newData)
        }
    }

    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }
}

/// Exists only to catch a tapped invitation.
final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    // The app was closed.
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        if let invitation = connectionOptions.cloudKitShareMetadata { Shared.invited(invitation) }
    }

    // The app was already open.
    func windowScene(_ windowScene: UIWindowScene,
                     userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        Shared.invited(cloudKitShareMetadata)
    }
}
