import Foundation

/// Where the keys for moving through the list land. The rows are the threads
/// on screen, top first.
public enum MobileKeyboard {
    /// The row a step away from `current`, stopping at either end. With no
    /// row to start from, or one that has left the list, the first row.
    public static func step(from current: String?, in ids: [String], by step: Int) -> String? {
        guard !ids.isEmpty else { return nil }
        guard let current, let index = ids.firstIndex(of: current) else {
            return ids[0]
        }
        return ids[min(max(index + step, 0), ids.count - 1)]
    }

    /// The row to move to when `current` is about to leave the list: the one
    /// under it, or the one over it at the end of the list.
    public static func neighbour(of current: String, in ids: [String]) -> String? {
        guard let index = ids.firstIndex(of: current) else { return nil }
        if index + 1 < ids.count {
            return ids[index + 1]
        }
        return index > 0 ? ids[index - 1] : nil
    }
}
