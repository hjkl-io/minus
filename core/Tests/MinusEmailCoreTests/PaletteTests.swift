import XCTest
@testable import MinusEmailCore

final class PaletteTests: XCTestCase {
    func testEmptyQueryReturnsCatalogOrder() {
        let palette = CommandPalette()
        let matches = palette.filter("")
        XCTAssertEqual(matches.count, palette.commands.count)
        XCTAssertEqual(matches.first?.command.id, "archive")
    }

    func testExactAndPrefixQueriesRankFirst() {
        let palette = CommandPalette()
        XCTAssertEqual(palette.filter("snooze").first?.command.id, "snooze")
        XCTAssertEqual(palette.filter("arch").first?.command.id, "archive")
        XCTAssertEqual(palette.filter("search").first?.command.id, "search")
    }

    func testKeywordAndSubsequenceMatching() {
        let palette = CommandPalette()
        XCTAssertEqual(palette.filter("undo").first?.command.id, "retract")
        XCTAssertEqual(palette.filter("sndltr").first?.command.id, "send-later")
        XCTAssertTrue(palette.filter("zzzz").isEmpty)
    }

    func testCatalogCoversCoreKeyboardFlows() {
        let ids = Set(CommandPalette.defaultCommands.map(\.id))
        for expected in ["archive", "reply", "star", "snooze", "label", "search", "compose", "send", "send-later", "retract"] {
            XCTAssertTrue(ids.contains(expected), "palette is missing \(expected)")
        }
        let archive = CommandPalette.defaultCommands.first { $0.id == "archive" }
        XCTAssertEqual(archive?.shortcut, "e")
        let sendLater = CommandPalette.defaultCommands.first { $0.id == "send-later" }
        XCTAssertEqual(sendLater?.shortcut, "⌘⇧↵")
    }

    func testFilterStaysUnderFiftyMilliseconds() {
        // The catalog is hand-curated (16 commands today). Stress it at 500 so
        // the budget has headroom if it grows, without measuring an unrealistic
        // 2,000-row sort in a debug build.
        let commands = (0..<500).map { index in
            PaletteCommand(
                id: "command-\(index)",
                title: "Action \(index)",
                keywords: ["keyword\(index)", "alternate\(index)"],
                action: .archive
            )
        }
        let palette = CommandPalette(commands: commands)
        _ = palette.filter("action")

        let clock = ContinuousClock()
        var samples: [Double] = []
        for index in 0..<30 {
            let start = clock.now
            let matches = palette.filter("action \(index)")
            let elapsed = clock.now - start
            XCTAssertFalse(matches.isEmpty)
            let components = elapsed.components
            samples.append(
                Double(components.seconds) * 1_000
                    + Double(components.attoseconds) / 1_000_000_000_000_000
            )
        }
        let sorted = samples.sorted()
        let p95 = sorted[Int((0.95 * Double(sorted.count - 1)).rounded())]
        XCTAssertLessThan(p95, 50, "palette filter p95 was \(p95)ms")
    }
}
