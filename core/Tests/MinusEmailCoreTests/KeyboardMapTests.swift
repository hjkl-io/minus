import XCTest
@testable import MinusEmailCore

final class KeyboardMapTests: XCTestCase {
    func testVimNavigationAndTriageKeys() {
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("j")), .nextThread)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("k")), .previousThread)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("x")), .toggleSelection)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("e")), .archive)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("r")), .reply)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("l")), .label)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("s")), .star)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("h")), .snooze)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("/")), .search)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("c")), .compose)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("u")), .toggleRead)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("escape")), .dismiss)
    }

    func testCommandShortcuts() {
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("k", modifiers: .command)), .openCommandPalette)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("z", modifiers: .command)), .retractLastSend)
        XCTAssertEqual(KeyboardMap.action(for: KeyPress("return", modifiers: .command)), .send)
        XCTAssertEqual(
            KeyboardMap.action(for: KeyPress("return", modifiers: [.command, .shift])),
            .sendLater
        )
    }

    func testUnhandledKeysReturnNil() {
        XCTAssertNil(KeyboardMap.action(for: KeyPress("q")))
        XCTAssertNil(KeyboardMap.action(for: KeyPress("e", modifiers: .option)))
    }

    func testDocumentedShortcutListCoversRequiredFlows() {
        let keys = KeyboardMap.documentedShortcuts.map(\.0)
        for expected in ["j / k", "x", "e", "r", "l", "/", "⌘K", "⌘Z", "⌘⇧↵"] {
            XCTAssertTrue(keys.contains(expected), "missing \(expected)")
        }
    }
}
