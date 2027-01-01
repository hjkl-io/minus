import Foundation

/// The measured latency budgets from the v1.3 plan, section 2. They are
/// acceptance criteria, so they live in code that tests and telemetry share.
public enum LatencyBudget: String, CaseIterable, Codable, Sendable {
    case coldStart
    case warmStart
    case threadOpen
    case triageServerConfirm
    case paletteOpen
    case paletteFilter
    case search
    case sendOptimistic
    case liveUpdate
    /// Server Gmail delivery event to the visible notification on this device.
    /// The app records it from the push payload's `eventAt`.
    case notificationDelivery

    public var thresholdMilliseconds: Double {
        switch self {
        case .coldStart: return 1_000
        case .warmStart: return 500
        case .threadOpen: return 50
        case .triageServerConfirm: return 1_000
        case .paletteOpen: return 100
        case .paletteFilter: return 50
        case .search: return 300
        case .sendOptimistic: return 300
        case .liveUpdate: return 1_500
        case .notificationDelivery: return 5_000
        }
    }
}

public struct LatencyReportLine: Codable, Equatable, Sendable {
    public let budget: LatencyBudget
    public let count: Int
    public let p50Milliseconds: Double
    public let p95Milliseconds: Double
    public let maxMilliseconds: Double
    public let thresholdMilliseconds: Double
    public let passes: Bool
}

public struct LatencySample: Codable, Equatable, Sendable {
    public let budget: LatencyBudget
    public let milliseconds: Double
    public let recordedAt: Date

    public init(budget: LatencyBudget, milliseconds: Double, recordedAt: Date = Date()) {
        self.budget = budget
        self.milliseconds = milliseconds
        self.recordedAt = recordedAt
    }
}

/// In-memory telemetry sink. Keeping the budget model here means every
/// measurement is held to the same thresholds rather than ad-hoc numbers.
public actor LatencyRecorder {
    private var samples: [LatencyBudget: [Double]] = [:]
    private var history: [LatencySample] = []

    public init() {}

    public func record(_ budget: LatencyBudget, milliseconds: Double, at date: Date = Date()) {
        samples[budget, default: []].append(milliseconds)
        history.append(LatencySample(budget: budget, milliseconds: milliseconds, recordedAt: date))
    }

    public func record(_ budget: LatencyBudget, duration: Duration, at date: Date = Date()) {
        let components = duration.components
        let milliseconds = Double(components.seconds) * 1_000
            + Double(components.attoseconds) / 1_000_000_000_000_000
        record(budget, milliseconds: milliseconds, at: date)
    }

    /// Measures an async operation and records it under `budget`.
    @discardableResult
    public func measure<T>(
        _ budget: LatencyBudget,
        _ operation: () async throws -> T
    ) async rethrows -> T {
        let clock = ContinuousClock()
        let start = clock.now
        let value = try await operation()
        let elapsed = clock.now - start
        record(budget, duration: elapsed)
        return value
    }

    public func values(for budget: LatencyBudget) -> [Double] {
        samples[budget] ?? []
    }

    public func p50(for budget: LatencyBudget) -> Double? {
        percentile(0.50, of: values(for: budget))
    }

    public func p95(for budget: LatencyBudget) -> Double? {
        percentile(0.95, of: values(for: budget))
    }

    public func passes(_ budget: LatencyBudget) -> Bool {
        guard let p95 = p95(for: budget) else { return false }
        return p95 <= budget.thresholdMilliseconds
    }

    public func report() -> [LatencyReportLine] {
        LatencyBudget.allCases.compactMap { budget in
            let values = values(for: budget)
            guard !values.isEmpty,
                  let p50 = percentile(0.50, of: values),
                  let p95 = percentile(0.95, of: values),
                  let max = values.max()
            else { return nil }
            return LatencyReportLine(
                budget: budget,
                count: values.count,
                p50Milliseconds: p50,
                p95Milliseconds: p95,
                maxMilliseconds: max,
                thresholdMilliseconds: budget.thresholdMilliseconds,
                passes: p95 <= budget.thresholdMilliseconds
            )
        }
    }

    public func exportJSONLines() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let lines = try history.map { sample -> String in
            let data = try encoder.encode(sample)
            return String(decoding: data, as: UTF8.self)
        }
        return Data((lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")).utf8)
    }

    /// Seeds the recorder from a previously exported JSONL log so a run that
    /// spans relaunches keeps its cold start, thread open, palette, triage,
    /// and send samples. Decoding stops at the first bad line and rethrows.
    public func restore(fromJSONLines data: Data) throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n") where !line.allSatisfy(\.isWhitespace) {
            let sample = try decoder.decode(LatencySample.self, from: Data(line.utf8))
            samples[sample.budget, default: []].append(sample.milliseconds)
            history.append(sample)
        }
        history.sort { $0.recordedAt < $1.recordedAt }
    }

    public func reset() {
        samples.removeAll()
        history.removeAll()
    }

    private func percentile(_ percentile: Double, of values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let rank = Int((percentile * Double(sorted.count - 1)).rounded())
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }
}
