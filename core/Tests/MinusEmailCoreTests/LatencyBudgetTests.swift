import XCTest
@testable import MinusEmailCore

final class LatencyBudgetTests: XCTestCase {
    func testBudgetThresholdsMatchThePlan() {
        XCTAssertEqual(LatencyBudget.coldStart.thresholdMilliseconds, 1_000)
        XCTAssertEqual(LatencyBudget.warmStart.thresholdMilliseconds, 500)
        XCTAssertEqual(LatencyBudget.threadOpen.thresholdMilliseconds, 50)
        XCTAssertEqual(LatencyBudget.triageServerConfirm.thresholdMilliseconds, 1_000)
        XCTAssertEqual(LatencyBudget.paletteOpen.thresholdMilliseconds, 100)
        XCTAssertEqual(LatencyBudget.paletteFilter.thresholdMilliseconds, 50)
        XCTAssertEqual(LatencyBudget.search.thresholdMilliseconds, 300)
        XCTAssertEqual(LatencyBudget.sendOptimistic.thresholdMilliseconds, 300)
        XCTAssertEqual(LatencyBudget.liveUpdate.thresholdMilliseconds, 1_500)
        XCTAssertEqual(LatencyBudget.notificationDelivery.thresholdMilliseconds, 5_000)
    }

    /// The latency report renders every case, so a new budget must be
    /// visible in `allCases`.
    func testNotificationDeliveryIsPartOfTheBudgetSet() {
        XCTAssertEqual(LatencyBudget.allCases.count, 10)
        XCTAssertTrue(LatencyBudget.allCases.contains(.notificationDelivery))
    }

    func testPercentilesAndPassFail() async {
        let recorder = LatencyRecorder()
        for value in 1...100 {
            await recorder.record(.search, milliseconds: Double(value))
        }
        await recorder.record(.paletteFilter, milliseconds: 80)

        let p50 = await recorder.p50(for: .search)
        let p95 = await recorder.p95(for: .search)
        XCTAssertEqual(p50, 51)
        XCTAssertEqual(p95, 95)

        let searchPasses = await recorder.passes(.search)
        XCTAssertTrue(searchPasses)
        let palettePasses = await recorder.passes(.paletteFilter)
        XCTAssertFalse(palettePasses)
    }

    func testReportIncludesOnlyMeasuredBudgets() async {
        let recorder = LatencyRecorder()
        await recorder.record(.threadOpen, milliseconds: 12)
        await recorder.record(.threadOpen, milliseconds: 20)

        let report = await recorder.report()
        XCTAssertEqual(report.count, 1)
        XCTAssertEqual(report.first?.budget, .threadOpen)
        XCTAssertEqual(report.first?.count, 2)
        XCTAssertEqual(report.first?.passes, true)
    }

    func testMeasureRecordsDuration() async throws {
        let recorder = LatencyRecorder()
        let value = try await recorder.measure(.paletteFilter) {
            try await Task.sleep(nanoseconds: 5_000_000)
            return 42
        }
        XCTAssertEqual(value, 42)
        let samples = await recorder.values(for: .paletteFilter)
        XCTAssertEqual(samples.count, 1)
        XCTAssertGreaterThan(samples[0], 0)
    }

    func testRaisedWarmStartBudgetPassesTheRecordedLaunch() async {
        let recorder = LatencyRecorder()
        await recorder.record(.warmStart, milliseconds: 283)
        await recorder.record(.warmStart, milliseconds: 391)
        await recorder.record(.warmStart, milliseconds: 432)

        let p95 = await recorder.p95(for: .warmStart)
        let passes = await recorder.passes(.warmStart)
        XCTAssertEqual(p95, 432)
        XCTAssertTrue(passes)
    }

    func testRestoreKeepsSamplesAcrossRelaunch() async throws {
        let first = LatencyRecorder()
        await first.record(.coldStart, milliseconds: 820, at: Date(timeIntervalSince1970: 1_700_000_000))
        await first.record(.threadOpen, milliseconds: 18, at: Date(timeIntervalSince1970: 1_700_000_010))
        let log = try await first.exportJSONLines()

        let second = LatencyRecorder()
        try await second.restore(fromJSONLines: log)
        await second.record(.warmStart, milliseconds: 240)

        let report = await second.report()
        XCTAssertEqual(report.map(\.budget), [.coldStart, .warmStart, .threadOpen])
        let cold = try XCTUnwrap(report.first { $0.budget == .coldStart })
        XCTAssertEqual(cold.count, 1)
        XCTAssertEqual(cold.p50Milliseconds, 820)
        let data = try await second.exportJSONLines()
        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        XCTAssertEqual(lines.count, 3)
    }

    func testRestoreRejectsMalformedLines() async {
        let recorder = LatencyRecorder()
        do {
            try await recorder.restore(fromJSONLines: Data("not json\n".utf8))
            XCTFail("expected decoding to throw")
        } catch {
            let report = await recorder.report()
            XCTAssertTrue(report.isEmpty)
        }
    }

    func testJSONLinesExport() async throws {
        let recorder = LatencyRecorder()
        await recorder.record(.search, milliseconds: 12, at: Date(timeIntervalSince1970: 1_700_000_000))
        let data = try await recorder.exportJSONLines()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"budget\":\"search\""))
        XCTAssertTrue(text.hasSuffix("\n"))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let line = try XCTUnwrap(text.split(separator: "\n").first)
        let sample = try decoder.decode(LatencySample.self, from: Data(line.utf8))
        XCTAssertEqual(sample.budget, .search)
    }
}
