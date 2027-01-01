import Intents
import UserNotifications
#if canImport(WidgetKit)
import WidgetKit
#endif

#if canImport(UIKit)
import UIKit
private typealias AvatarColor = UIColor
private typealias AvatarFont = UIFont
#else
import AppKit
private typealias AvatarColor = NSColor
private typealias AvatarFont = NSFont
#endif

/// Runs when a new-mail alert arrives. An alert that came through the relay
/// is sealed, so that the relay could not read it: it is opened here with
/// the key the app keeps in the Keychain. Then the sender is put beside the
/// alert: it becomes a message from a person, with their initials where
/// the app icon would be. It makes no network request.
final class NotificationService: UNNotificationServiceExtension {
    private var deliver: ((UNNotificationContent) -> Void)?
    /// What to show if time runs out: the alert as far as it has got.
    private var original: UNNotificationContent?

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        deliver = contentHandler
        original = request.content

        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        Self.open(content)
        // Opened is worth showing even if the sender's picture, which
        // comes next, takes too long or fails.
        original = content.copy() as? UNNotificationContent ?? request.content
        let info = content.userInfo
        let email = (info["senderEmail"] as? String) ?? ""
        let name = ((info["senderName"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
        let shown = name.isEmpty ? email : name
        // A notification about a thread gets the app's buttons under it:
        // archive, and reply. The name is the one the app registers.
        if info["threadId"] is String {
            content.categoryIdentifier = "MINUS_MAIL"
        }
        Self.tellWidgets(thread: info["threadId"] as? String, sender: shown, subject: content.title)
        guard !shown.isEmpty else {
            contentHandler(content)
            deliver = nil
            return
        }

        // The sender takes the title. An alert from a person has no line
        // of its own for the subject, so it goes first in the text.
        content.body = Self.text(subject: content.title, preview: content.body, sender: [name, email])

        let image = INImage(imageData: Avatar.png(for: shown, seed: email.isEmpty ? shown : email))
        let sender = INPerson(
            personHandle: INPersonHandle(value: email.isEmpty ? shown : email, type: .emailAddress),
            nameComponents: nil,
            displayName: shown,
            image: image,
            contactIdentifier: nil,
            customIdentifier: email.isEmpty ? shown : email
        )
        let intent = INSendMessageIntent(
            recipients: nil,
            outgoingMessageType: .outgoingMessageText,
            content: content.body,
            speakableGroupName: nil,
            conversationIdentifier: info["threadId"] as? String,
            serviceName: nil,
            sender: sender,
            attachments: nil
        )
        #if canImport(UIKit)
        intent.setImage(image, forParameterNamed: \.sender)
        #endif

        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        interaction.donate(completion: nil)

        do {
            contentHandler(try content.updating(from: intent))
        } catch {
            // Without the capability the plain alert is still correct.
            contentHandler(content)
        }
        deliver = nil
    }

    /// The subject over the preview. For mail with no preview the server
    /// sends who it is from, which the title says already.
    static func text(subject: String, preview: String, sender: [String]) -> String {
        let lines = [subject, sender.contains(preview) ? "" : preview]
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Opens a sealed alert and puts what it says in the relay's place: the
    /// title and body, and the fields the app reads when the alert is
    /// tapped. An alert that does not open keeps the relay's words, and a
    /// tap on it opens the app, which then fetches the mail itself.
    private static func open(_ content: UNMutableNotificationContent) {
        var info = content.userInfo
        guard let sealed = info["sealed"] as? String else { return }
        // An alert that stays sealed says why under the relay's words, so
        // that "New mail" alone means this extension never ran at all.
        guard let key = AlertKeychain.privateKey() else {
            content.body = "Open Minus to read it."
            return
        }
        guard let opened = AlertSeal.open(sealed, privateKey: key),
              let alert = AlertSeal.fields(opened)
        else {
            content.body = "Open Minus to read it. This alert was sealed for an earlier sign-in."
            return
        }
        content.title = alert["title"] ?? content.title
        content.body = alert["body"] ?? ""
        if let thread = alert["threadId"], !thread.isEmpty {
            content.threadIdentifier = thread
        }
        for (name, value) in alert where name != "title" && name != "body" {
            info[name] = value
        }
        // It is now an ordinary alert: nothing sealed is left in it.
        info["sealed"] = nil
        info["minus"] = nil
        content.userInfo = info
    }

    /// Puts the mail first in what the widgets show. The system shows an
    /// alert without starting the app, which is who tells the widgets
    /// otherwise: without this an alert could arrive and a widget beside
    /// it not know of the mail.
    private static func tellWidgets(thread: String?, sender: String, subject: String) {
        guard let thread, !thread.isEmpty,
              let kept = WidgetSnapshot.decoded(WidgetKeychain.read()),
              let prefix = AlertKeychain.teamPrefix()
        else { return }
        let news = WidgetSnapshot.Mail(id: thread, sender: sender, subject: subject, date: Date(), unread: true)
        guard let data = try? JSONEncoder().encode(kept.announcing(news)),
              WidgetKeychain.save(data, prefix: prefix)
        else { return }
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }

    override func serviceExtensionTimeWillExpire() {
        if let deliver, let original {
            deliver(original)
        }
    }
}

enum Avatar {
    private static let colors: [AvatarColor] = [
        AvatarColor(red: 0.02, green: 0.41, blue: 0.96, alpha: 1),
        AvatarColor(red: 0.16, green: 0.50, blue: 0.56, alpha: 1),
        AvatarColor(red: 0.55, green: 0.33, blue: 0.80, alpha: 1),
        AvatarColor(red: 0.80, green: 0.36, blue: 0.24, alpha: 1),
        AvatarColor(red: 0.24, green: 0.55, blue: 0.33, alpha: 1),
    ]

    static func initials(_ name: String) -> String {
        let words = name.contains("@")
            ? [Substring(name)]
            : name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }

    /// A round-cropped square is drawn by the system; this fills the square.
    static func png(for name: String, seed: String) -> Data {
        let side: CGFloat = 120
        // The same person always gets the same colour.
        let index = seed.lowercased().unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 9973 }
        let color = colors[index % colors.count]
        let text = initials(name) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: AvatarFont.systemFont(ofSize: side * 0.4, weight: .semibold),
            .foregroundColor: AvatarColor.white,
        ]
        let size = text.size(withAttributes: attributes)
        let origin = CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2)
        #if canImport(UIKit)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        return renderer.pngData { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            text.draw(at: origin, withAttributes: attributes)
        }
        #else
        let pixels = Int(side * 2)
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixels,
            pixelsHigh: pixels,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            return Data()
        }
        bitmap.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        color.setFill()
        NSRect(x: 0, y: 0, width: side, height: side).fill()
        text.draw(at: origin, withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.representation(using: .png, properties: [:]) ?? Data()
        #endif
    }
}
