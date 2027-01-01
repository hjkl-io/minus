/// Motion is functional, never decorative. Hard budget: transitions stay at or
/// below 200ms and only communicate state (row committed, send released, retract).
public enum MinusEmailMotion {
    public static let quick: Double = 0.12
    public static let standard: Double = 0.18
    public static let maximum: Double = 0.20

    public static let allDurations: [Double] = [quick, standard, maximum]
}
