import MinusEmailCore
import MinusEmailIOS
import Foundation
import UserNotifications

#if canImport(UIKit)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Authorization and notification routing. `UserNotifications` exists on
/// macOS as well, so everything except the remote-registration call compiles
/// on the macOS CI runner too.
/// Which account a notification is about: the server's name for it, or for
/// a reminder the phone set itself, the phone's own.
struct PushTarget: Equatable, Sendable {
    var serverAccountID: String?
    var accountKey: String?
}

/// What one of a notification's own buttons asks for.
enum PushAction: Equatable, Sendable {
    case archive
    case reply(String)
}

final class PushCenter: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    static let shared = PushCenter()

    /// The kind of notification that is about one thread, and its buttons.
    static let mailCategory = "MINUS_MAIL"
    static let archiveAction = "MINUS_ARCHIVE"
    static let replyAction = "MINUS_REPLY"
    /// Where a reminder the phone set carries the account it is for.
    static let accountKeyField = "minusEmailAccountKey"
    /// On a reminder of an event the phone set: the event it is of.
    static let eventField = "minusEmailEventID"

    var onToken: ((String) -> Void)?
    /// The event, the account it is for, and whether it was tapped.
    var onNotification: ((MinusEmailPushPayload, PushTarget, Bool) -> Void)?
    /// A button under a notification was used: what it asks, the thread, the
    /// account, and what to call when it is done.
    var onAction: ((PushAction, String, PushTarget, @escaping () -> Void) -> Void)?
    var onFailure: ((String) -> Void)?
    /// A silent push woke the app; call the closure when the refresh is done.
    var onBackground: ((@escaping () -> Void) -> Void)?

    func receivedBackground(completion: @escaping () -> Void) {
        guard let onBackground else {
            completion()
            return
        }
        onBackground(completion)
    }

    /// Becomes the one the system tells about notifications, and says which
    /// buttons a notification about a thread has: archive it, or answer it
    /// from where the notification is.
    func install() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let archive = UNNotificationAction(
            identifier: Self.archiveAction,
            title: "Archive",
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "archivebox")
        )
        let reply = UNTextInputNotificationAction(
            identifier: Self.replyAction,
            title: "Reply",
            options: [],
            icon: UNNotificationActionIcon(systemImageName: "arrowshape.turn.up.left"),
            textInputButtonTitle: "Send",
            textInputPlaceholder: "Reply"
        )
        center.setNotificationCategories([
            UNNotificationCategory(
                identifier: Self.mailCategory,
                actions: [archive, reply],
                intentIdentifiers: [],
                options: []
            ),
        ])
    }

    func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(
            options: [.alert, .badge, .sound]
        ) { granted, error in
            if let error {
                self.onFailure?(String(describing: error))
                return
            }
            guard granted else {
                self.onFailure?("Notifications are turned off for Minus in the Settings app.")
                return
            }
            #if canImport(UIKit)
            DispatchQueue.main.async {
                UIApplication.shared.registerForRemoteNotifications()
            }
            #elseif os(macOS)
            DispatchQueue.main.async {
                NSApplication.shared.registerForRemoteNotifications()
            }
            #endif
        }
    }

    func receivedToken(_ hex: String) {
        onToken?(hex)
    }

    func registrationFailed(_ message: String) {
        onFailure?(message)
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        let action: PushAction?
        switch response.actionIdentifier {
        case Self.archiveAction:
            action = .archive
        case Self.replyAction:
            action = (response as? UNTextInputNotificationResponse).map { .reply($0.userText) }
        default:
            action = nil
        }
        guard let action else {
            if info[Self.eventField] != nil {
                // A reminder of an event: the calendar, on its account.
                let key = info[Self.accountKeyField] as? String
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .minusEmailShowCalendar, object: key)
                }
            } else {
                deliver(info, opened: true)
            }
            completionHandler()
            return
        }
        guard let threadID = info["threadId"] as? String, let onAction else {
            completionHandler()
            return
        }
        // The app may have been started for this alone: it is done when the
        // account has done it.
        onAction(action, threadID, Self.target(of: info), completionHandler)
    }

    private static func target(of userInfo: [AnyHashable: Any]) -> PushTarget {
        PushTarget(
            serverAccountID: userInfo["accountId"] as? String,
            accountKey: userInfo[accountKeyField] as? String
        )
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        // A foreground delivery is a quiet refresh; the list reconciles itself.
        deliver(notification.request.content.userInfo, opened: false)
        completionHandler([.banner, .list])
    }

    private func deliver(_ userInfo: [AnyHashable: Any], opened: Bool) {
        let stringKeyed = userInfo.reduce(into: [String: Any]()) { result, pair in
            if let key = pair.key as? String {
                result[key] = pair.value
            }
        }
        guard let payload = MobilePush.event(userInfo: stringKeyed) else { return }
        onNotification?(
            opened ? payload : MobilePush.withoutNavigation(payload),
            Self.target(of: userInfo),
            opened
        )
    }
}

#if canImport(UIKit)
/// Receives the APNs registration callbacks. SwiftUI installs this through
/// `@UIApplicationDelegateAdaptor`; the token and taps are routed through
/// `PushCenter`, which the app model configures.
public final class RemoteNotificationDelegate: NSObject, UIApplicationDelegate {
    public func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        PushCenter.shared.install()
        // Before any notification is handed over: one of its buttons can
        // start the app with no window.
        MobileAccountsModel.shared.start()
        return true
    }

    public func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        PushCenter.shared.receivedToken(MobilePush.deviceTokenHex(deviceToken))
    }

    public func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        PushCenter.shared.receivedBackground {
            completionHandler(.newData)
        }
    }

    public func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        PushCenter.shared.registrationFailed(String(describing: error))
    }
}
#elseif os(macOS)
/// The same callbacks from the Mac's own toolkit, installed through
/// `@NSApplicationDelegateAdaptor`.
public final class RemoteNotificationDelegate: NSObject, NSApplicationDelegate {
    public func applicationDidFinishLaunching(_ notification: Notification) {
        PushCenter.shared.install()
        MainActor.assumeIsolated {
            MobileAccountsModel.shared.start()
        }
    }

    public func application(
        _ application: NSApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        PushCenter.shared.receivedToken(MobilePush.deviceTokenHex(deviceToken))
    }

    public func application(
        _ application: NSApplication,
        didReceiveRemoteNotification userInfo: [String: Any]
    ) {
        PushCenter.shared.receivedBackground {}
    }

    public func application(
        _ application: NSApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        PushCenter.shared.registrationFailed(String(describing: error))
    }

    /// A mail app stays open with its window closed, as Mail does: new mail
    /// still arrives, and the Dock icon brings the window back.
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}
#else
public final class RemoteNotificationDelegate: NSObject {}
#endif

/// Cross-platform facade for APNs registration.
public enum PushNotifications {
    /// The number on the app icon. It needs the notification permission,
    /// and does nothing without it.
    public static func setBadge(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(max(0, count)) { _ in }
    }

    public static func configure(
        onToken: @escaping (String) -> Void,
        onNotification: @escaping (MinusEmailPushPayload) -> Void,
        onFailure: @escaping (String) -> Void,
        onBackground: @escaping (@escaping () -> Void) -> Void
    ) {
        PushCenter.shared.onBackground = onBackground
        PushCenter.shared.onToken = onToken
        PushCenter.shared.onNotification = { payload, _, _ in onNotification(payload) }
        PushCenter.shared.onFailure = onFailure
    }

    /// A notification from the app itself, shown at once: for something
    /// done out of sight that did not work.
    static func tell(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        )
    }

    /// New mail found by the device itself, said as a server's alert
    /// says it: who, about what, and how it begins. A tap opens the
    /// thread, and the buttons under it work. Shown once per thread.
    static func announce(threadID: String, accountKey: String, title: String, subtitle: String, body: String) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.subtitle = subtitle
            content.body = body
            content.sound = .default
            content.threadIdentifier = threadID
            content.userInfo = [
                "aps": ["alert": title],
                "threadId": threadID,
                PushCenter.accountKeyField: accountKey,
            ]
            content.categoryIdentifier = PushCenter.mailCategory
            center.add(UNNotificationRequest(identifier: "mail:\(threadID)", content: content, trigger: nil))
        }
    }

    public static func requestAuthorization() {
        PushCenter.shared.requestAuthorization()
    }

    // MARK: - Reminders the phone sets itself

    private static func reminderID(_ threadID: String) -> String {
        "snooze:\(threadID)"
    }

    /// A notification from this phone at the time a snoozed thread comes
    /// back, for an account no server reminds. A tap opens the thread. It
    /// does nothing unless notifications are allowed; setting one again for
    /// the same thread replaces the first.
    public static func setReminder(
        threadID: String,
        accountKey: String,
        title: String,
        body: String,
        at date: Date
    ) {
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            // The shape of a notification about a thread, so a tap is
            // handled as one.
            content.userInfo = [
                "aps": ["alert": title],
                "threadId": threadID,
                PushCenter.accountKeyField: accountKey,
            ]
            content.categoryIdentifier = PushCenter.mailCategory
            let trigger = UNTimeIntervalNotificationTrigger(
                timeInterval: max(1, date.timeIntervalSinceNow),
                repeats: false
            )
            center.add(UNNotificationRequest(identifier: reminderID(threadID), content: content, trigger: trigger))
        }
    }

    public static func cancelReminders(threadIDs: [String]) {
        guard !threadIDs.isEmpty else { return }
        UNUserNotificationCenter.current()
            .removePendingNotificationRequests(withIdentifiers: threadIDs.map(reminderID))
    }

    /// Takes back every reminder this phone set: the account signed out.
    /// Another account's reminders of events are set again when its
    /// calendar is next read.
    public static func cancelAllReminders() {
        let center = UNUserNotificationCenter.current()
        center.getPendingNotificationRequests { requests in
            let ours = requests.map(\.identifier).filter { $0.hasPrefix("snooze:") || $0.hasPrefix("event:") }
            center.removePendingNotificationRequests(withIdentifiers: ours)
        }
    }

    /// The reminders of one account's events, in place of the ones set for
    /// it before. They are shown by the system at their times whether or
    /// not the app is running. A tap opens the calendar.
    public static func setEventReminders(_ reminders: [MobileCalendarReminder], accountKey: String) {
        let center = UNUserNotificationCenter.current()
        let prefix = "event:\(accountKey):"
        center.getPendingNotificationRequests { requests in
            let before = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
            center.removePendingNotificationRequests(withIdentifiers: before)
            guard !reminders.isEmpty else { return }
            center.getNotificationSettings { settings in
                guard settings.authorizationStatus == .authorized else { return }
                for reminder in reminders {
                    let content = UNMutableNotificationContent()
                    content.title = reminder.title
                    content.body = reminder.body
                    content.sound = .default
                    content.userInfo = [
                        PushCenter.eventField: reminder.eventID,
                        PushCenter.accountKeyField: accountKey,
                    ]
                    let trigger = UNTimeIntervalNotificationTrigger(
                        timeInterval: max(1, reminder.at.timeIntervalSinceNow),
                        repeats: false
                    )
                    center.add(
                        UNNotificationRequest(
                            identifier: prefix + reminder.id,
                            content: content,
                            trigger: trigger
                        )
                    )
                }
            }
        }
    }
}
