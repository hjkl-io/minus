import XCTest
@testable import MinusEmailDesign

final class DesignTokenTests: XCTestCase {
    func testSpacingScaleIsStrictlyAscending() {
        let scale = MinusEmailSpacing.scale
        XCTAssertEqual(scale.first, 0)
        for (lower, upper) in zip(scale, scale.dropFirst()) {
            XCTAssertLessThan(lower, upper, "spacing scale must increase monotonically")
        }
        for value in scale.dropFirst() {
            XCTAssertEqual(value.truncatingRemainder(dividingBy: 2), 0, "scale is a 2pt grid")
        }
    }

    func testTypeRampIsAscendingAndReadable() {
        let ramp = MinusEmailTypography.ramp
        for style in ramp {
            XCTAssertGreaterThanOrEqual(style.lineHeight, style.size, "line-height must not clip")
            XCTAssertGreaterThan(style.lineHeightMultiple, 1.0)
        }
        for (smaller, larger) in zip(ramp, ramp.dropFirst()) {
            XCTAssertLessThan(smaller.size, larger.size, "type ramp must increase monotonically")
        }
    }

    func testTheMacRampIsSmallerAndAscending() {
        let ramp = MinusEmailTypography.ramp
        for style in ramp {
            XCTAssertLessThan(style.macSize, style.size)
            XCTAssertEqual(style.macSize, style.macSize.rounded(), "the Mac's sizes are whole")
            XCTAssertEqual(style.size(onMac: true), style.macSize)
            XCTAssertEqual(style.lineSpacing(onMac: false), style.lineHeight - style.size)
        }
        for (smaller, larger) in zip(ramp, ramp.dropFirst()) {
            XCTAssertLessThan(smaller.macSize, larger.macSize)
        }
        XCTAssertEqual(MinusEmailTypography.body.macSize, 14)
    }

    func testWhatIsDrawnOnTheAccentCanBeRead() {
        for palette in [MinusEmailPalette.light, MinusEmailPalette.dark] {
            XCTAssertGreaterThanOrEqual(palette.onAccent.contrastRatio(against: palette.accent), 4.5)
            for colour in [palette.success, palette.warning] {
                XCTAssertGreaterThanOrEqual(colour.contrastRatio(against: palette.background), 4.5)
                XCTAssertGreaterThanOrEqual(colour.contrastRatio(against: palette.surface), 4.5)
            }
        }
    }

    func testSizesGrowAndAFingerCanHitALargeControl() {
        for sizes in [MinusEmailIconSize.small, MinusEmailIconSize.medium, MinusEmailIconSize.large] {
            XCTAssertLessThan(sizes.mac, sizes.touch)
        }
        XCTAssertLessThan(MinusEmailIconSize.small.touch, MinusEmailIconSize.medium.touch)
        XCTAssertLessThan(MinusEmailIconSize.medium.touch, MinusEmailIconSize.large.touch)
        XCTAssertGreaterThanOrEqual(MinusEmailControlSize.large, 44)
        XCTAssertLessThan(MinusEmailSheetWidth.narrow, MinusEmailSheetWidth.regular)
        XCTAssertLessThan(MinusEmailSheetWidth.regular, MinusEmailSheetWidth.wide)
        XCTAssertLessThan(MinusEmailSheetHeight.short, MinusEmailSheetHeight.regular)
        XCTAssertLessThan(MinusEmailSheetHeight.regular, MinusEmailSheetHeight.tall)
        XCTAssertLessThan(MinusEmailIconSize.tiny.touch, MinusEmailIconSize.small.touch)
        XCTAssertLessThan(MinusEmailBar.actionHeight.touch, MinusEmailBar.tallHeight.touch)
        XCTAssertGreaterThanOrEqual(MinusEmailRowHeight.menu.touch, 44)
        XCTAssertLessThanOrEqual(MinusEmailSwitchWidth.narrowest, MinusEmailSwitchWidth.widest.touch)
    }

    func testOnlyWhatFloatsHighestHasTheDeepestShadow() {
        XCTAssertEqual(MinusEmailShadow.none.opacity, 0)
        XCTAssertLessThan(MinusEmailShadow.raised.radius, MinusEmailShadow.floating.radius)
        XCTAssertLessThan(MinusEmailShadow.floating.radius, MinusEmailShadow.menu.radius)
        XCTAssertLessThan(MinusEmailOpacity.tint, MinusEmailOpacity.fill)
        XCTAssertLessThan(MinusEmailOpacity.thinVeil, MinusEmailOpacity.veil)
    }

    func testTextContrastMeetsAA() {
        let threshold = 4.5
        for palette in [MinusEmailPalette.light, MinusEmailPalette.dark] {
            for background in [palette.background, palette.surface] {
                XCTAssertGreaterThanOrEqual(
                    palette.textPrimary.contrastRatio(against: background), 7.0,
                    "primary text should meet AAA (\(palette.textPrimary.hexString) on \(background.hexString))"
                )
                XCTAssertGreaterThanOrEqual(
                    palette.textSecondary.contrastRatio(against: background), threshold,
                    "secondary text must meet AA (\(palette.textSecondary.hexString) on \(background.hexString))"
                )
                XCTAssertGreaterThanOrEqual(
                    palette.textTertiary.contrastRatio(against: background), threshold,
                    "tertiary text must meet AA (\(palette.textTertiary.hexString) on \(background.hexString))"
                )
            }
            for accent in [palette.accent, palette.danger] {
                XCTAssertGreaterThanOrEqual(
                    accent.contrastRatio(against: palette.background), threshold,
                    "accent must meet AA (\(accent.hexString) on \(palette.background.hexString))"
                )
            }
        }
    }

    func testAccentWorksOnSelection() {
        for palette in [MinusEmailPalette.light, MinusEmailPalette.dark] {
            XCTAssertGreaterThanOrEqual(
                palette.textPrimary.contrastRatio(against: palette.selection), 7.0,
                "selected rows keep readable primary text"
            )
            XCTAssertGreaterThanOrEqual(
                palette.accent.contrastRatio(against: palette.selection), 3.0,
                "accent remains distinguishable on selection"
            )
        }
    }

    func testMotionStaysWithinBudget() {
        for duration in MinusEmailMotion.allDurations {
            XCTAssertLessThanOrEqual(duration, MinusEmailMotion.maximum)
            XCTAssertGreaterThan(duration, 0)
        }
        XCTAssertLessThanOrEqual(MinusEmailMotion.maximum, 0.20)
    }

    func testFocusRingIsVisible() {
        XCTAssertGreaterThanOrEqual(MinusEmailFocus.ringWidth, 2)
        XCTAssertGreaterThanOrEqual(MinusEmailFocus.ringOffset, 1)
    }
}
