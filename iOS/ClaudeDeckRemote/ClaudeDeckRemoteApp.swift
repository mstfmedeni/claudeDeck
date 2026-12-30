import SwiftUI
import UserNotifications

@main
struct ClaudeDeckRemoteApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        // A window per session (iPad). The value follows the window's selection, so "Open in New
        // Window" brings forward the window already showing that session.
        WindowGroup(for: UUID.self) { $session in
            RootView(windowSession: $session)
                .environment(delegate.store)
                .onOpenURL { url in
                    if let link = OwnerLink(url: url) {
                        delegate.store.open(link)
                    } else if ScreenTab.isScreenLink(url) {
                        delegate.store.screenRequest = ScreenRequest(url: nil)
                    } else if ScreenTab.isVNCLink(url) {
                        delegate.store.screenRequest = ScreenRequest(url: url)
                    } else {
                        delegate.store.pair(link: url.absoluteString)
                    }
                }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    // Inactive (a system alert, Notification Center pulled down) still counts as in front.
                    delegate.store.setActive(phase != .background)
                }
        }
        .commands { ConversationTextSizeCommands() }
    }
}

/// View menu (iPad menu bar, ⌘-key overlay): the conversation's text size.
struct ConversationTextSizeCommands: Commands {
    @AppStorage(ConversationTextSize.key) private var textSize = ConversationTextSize.standard
    @AppStorage(ConversationTextSize.sidebarKey) private var sidebarSize = ConversationTextSize.standard

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Button("Larger Text") { textSize = ConversationTextSize.listStep(textSize, by: 1) }
                .keyboardShortcut("+", modifiers: .command)
            Button("Smaller Text") { textSize = ConversationTextSize.listStep(textSize, by: -1) }
                .keyboardShortcut("-", modifiers: .command)
            Button("Default Size") { textSize = ConversationTextSize.standard }
                .keyboardShortcut("0", modifiers: .command)
            Divider()
            Button("Larger List Text") { sidebarSize = ConversationTextSize.listStep(sidebarSize, by: 1) }
                .keyboardShortcut("+", modifiers: [.command, .option])
            Button("Smaller List Text") { sidebarSize = ConversationTextSize.listStep(sidebarSize, by: -1) }
                .keyboardShortcut("-", modifiers: [.command, .option])
        }
    }
}

@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    let store = RemoteStore()
    #if DEBUG || targetEnvironment(simulator)
    private var debug: DebugHooks?
    #endif

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        LocalAlerts.registerCategories()
        // Screenshot runs (debug hooks) skip the system prompt, which would cover the frames.
        if ProcessInfo.processInfo.environment["CLAUDEDECK_NO_NOTIFY_PROMPT"] == nil {
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        }
        // The token doesn't depend on the alert permission; the Mac needs it either way.
        application.registerForRemoteNotifications()
        store.onConnected = { [weak store] in
            guard let store else { return }
            PushRegistration.shared.register(with: store)
        }
        #if DEBUG || targetEnvironment(simulator)
        debug = DebugHooks.startIfRequested(store: store)
        #endif
        return true
    }

    // MARK: Push registration (the Mac sends the pushes, see PushRegistration)

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRegistration.shared.token = deviceToken
        PushRegistration.shared.register(with: store)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushRegistration.shared.lastError = error.localizedDescription
    }

    // MARK: UNUserNotificationCenterDelegate

    // The completion-handler forms, not the async ones: UIKit asserts that the handler is called on
    // the main thread, and Swift calls it from a background thread after an async method.

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let tap = NotificationTap(action: response.actionIdentifier, portfolio: info["portfolio"] != nil,
                                  inbox: info["inbox"] as? String, decision: info["decision"] is String,
                                  sessionID: (info["sessionID"] as? String).flatMap(UUID.init(uuidString:)),
                                  stamp: (info["stamp"] as? String).flatMap(Double.init) ?? (info["stamp"] as? Double))
        nonisolated(unsafe) let done = completionHandler
        Task { @MainActor in
            await self.handle(tap)
            done()
        }
    }

    private func handle(_ tap: NotificationTap) async {
        // The daily digest of what waits on the owner: the Portfolio, on Waiting on you.
        if tap.portfolio {
            store.openPortfolio(waiting: true)
            return
        }
        // An Owner Inbox message (the Mac's push or this app's banner): the inbox, at it.
        if let message = tap.inbox {
            store.openInbox(at: message)
            return
        }
        // A decision a session asked (the Mac's push): Your Decisions, where it waits.
        if tap.decision {
            store.inboxUI.decisionsRequest = InboxShowRequest()
            return
        }
        guard let id = tap.sessionID else { return }
        if tap.action == UNNotificationDefaultActionIdentifier { store.open(id) }
        // Allow / Deny: connect, answer, wait for the Mac (iOS gives us ~30 s).
        guard tap.action == LocalAlerts.approveAction || tap.action == LocalAlerts.denyAction, let stamp = tap.stamp else { return }
        let applied = await store.answerAndWait(id, stamp: stamp, approve: tap.action == LocalAlerts.approveAction)
        if !applied {
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Couldn't answer")
            content.body = String(localized: "That prompt was already answered or changed on the other Mac.")
            try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "answer-failed-\(id.uuidString)", content: content, trigger: nil))
        }
    }
}

/// What a tapped notification says (its userInfo isn't Sendable).
private struct NotificationTap: Sendable {
    var action: String
    var portfolio: Bool
    var inbox: String?
    var decision: Bool
    var sessionID: UUID?
    var stamp: Double?
}
