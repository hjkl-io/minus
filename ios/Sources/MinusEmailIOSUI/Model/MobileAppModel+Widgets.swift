import MinusEmailIOS
import Foundation

extension MobileAppModel {
    /// Carries out a tap on a widget. False when the link is not a
    /// widget's, and is someone else's to answer.
    func open(widgetLink url: URL) -> Bool {
        guard url.scheme == WidgetLink.scheme else { return false }
        switch url.host {
        case "calendar":
            tab = .calendar
        case "search":
            tab = .mail
            path = []
            keyRequest = .search
        default:
            tab = .mail
        }
        return true
    }
}
