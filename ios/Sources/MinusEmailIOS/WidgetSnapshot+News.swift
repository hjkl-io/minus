import Foundation

// This file is also compiled into the widget and notification extensions,
// which do not link the package: it uses only Foundation.

extension WidgetSnapshot {
    /// The snapshot with a thread an alert has just told of put first.
    ///
    /// The system shows an alert without starting the app, so the
    /// extension that draws the alert adds the mail itself. It knows one
    /// thread and not the inbox: the app writes the whole of it over this
    /// when it next runs.
    public func announcing(_ news: Mail) -> WidgetSnapshot {
        guard signedIn else { return self }
        var next = self
        let known = mail.first { $0.id == news.id }
        next.mail = Array(([news] + mail.filter { $0.id != news.id }).prefix(Self.mailLimit))
        // A thread already counted as unread is still one thread.
        if known?.unread != true {
            next.unread += 1
        }
        next.savedAt = news.date
        return next
    }

    /// True when a widget would draw the two alike: they differ at most
    /// in when they were saved.
    public func showsTheSame(as other: WidgetSnapshot) -> Bool {
        var same = other
        same.savedAt = savedAt
        return same == self
    }

    /// What was last left for the widgets, or nil when there is nothing.
    public static func decoded(_ data: Data?) -> WidgetSnapshot? {
        data.flatMap { try? JSONDecoder().decode(WidgetSnapshot.self, from: $0) }
    }
}
