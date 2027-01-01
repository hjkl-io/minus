/// A sideways swipe over the calendar steps to the next period or the one
/// before: a day, a week or a month, like the arrows above it.
public enum MobileCalendarSwipe {
    /// How far across a finger has to travel before it counts.
    public static let distance: Double = 50

    /// The step a finished drag asks for: 1 for a swipe to the left (on to
    /// what comes next), -1 for a swipe to the right, nil for anything else.
    /// A drag that is mostly up or down is the timeline being scrolled.
    public static func step(dx: Double, dy: Double) -> Int? {
        guard abs(dx) >= distance, abs(dx) >= abs(dy) * 2 else {
            return nil
        }
        return dx < 0 ? 1 : -1
    }
}
