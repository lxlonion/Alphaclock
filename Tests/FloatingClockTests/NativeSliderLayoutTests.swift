import AppKit
import XCTest
import ClockCore
@testable import FloatingClock

final class NativeSliderLayoutTests: XCTestCase {
    func testSettingsSliderTracksShareNativeSizeAndAlignment() throws {
        _ = NSApplication.shared
        var settings = ClockSettings()
        settings.contentTransparency = 25
        let controller = AdvancedSettingsWindowController(settings: settings)
        let content = try XCTUnwrap(controller.window?.contentView)
        content.layoutSubtreeIfNeeded()

        let sliders = [controller.transparencyRow, controller.contentTransparencyRow,
                       controller.backgroundTransparencyRow, controller.faceSizeRow,
                       controller.minuteOpacityRow, controller.minuteSizeRow].map(\.slider)
        try assertAlignedTracks(sliders, in: content)
        XCTAssertEqual(controller.transparencyRow.slider.accessibilityLabel(), "整体透明度 · 手动分层")
        for enabled in [false, true, false] {
            settings.showsMinuteNumerals = enabled
            controller.settings = settings
            for row in [controller.minuteOpacityRow, controller.minuteSizeRow] {
                XCTAssertEqual(row.slider.isEnabled, enabled)
                let track = try XCTUnwrap(row.slider.superview as? NativeSliderTrack)
                for icon in track.arrangedSubviews.compactMap({ $0 as? NSImageView }) {
                    XCTAssertEqual(icon.contentTintColor, enabled ? .secondaryLabelColor : .disabledControlTextColor)
                }
                let rangeLabels = row.subviews.compactMap { $0 as? NSTextField }.filter { $0.stringValue.contains(" · ") }
                XCTAssertEqual(rangeLabels.count, 2)
                for label in rangeLabels {
                    XCTAssertEqual(label.textColor, enabled ? .secondaryLabelColor : .disabledControlTextColor)
                }
            }
        }
    }

    func testMenuSliderTracksShareNativeSizeAndAlignment() throws {
        _ = NSApplication.shared
        let controller = MenuController(settings: ClockSettings(), includeStatusItem: false)
        let rows = [controller.transparencyView, controller.contentTransparencyView, controller.backgroundTransparencyView]
        for row in rows {
            row.layoutSubtreeIfNeeded()
            let track = try XCTUnwrap(row.slider.superview as? NativeSliderTrack)
            XCTAssertTrue(row.bounds.contains(track.frame))
            XCTAssertGreaterThan(row.bounds.height, track.frame.height)
        }
        try assertAlignedTracks(rows.map(\.slider), in: nil)
    }

    private func assertAlignedTracks(_ sliders: [NSSlider], in ancestor: NSView?,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let native = NSSlider(value: 0, minValue: 0, maxValue: 90, target: nil, action: nil)
        native.controlSize = .regular
        let first = try XCTUnwrap(sliders.first, file: file, line: line)
        let firstRect = first.convert(first.bounds, to: ancestor)
        for slider in sliders {
            let track = try XCTUnwrap(slider.superview as? NativeSliderTrack, file: file, line: line)
            let icons = track.arrangedSubviews.compactMap { $0 as? NSImageView }
            let rect = slider.convert(slider.bounds, to: ancestor)
            XCTAssertEqual(slider.controlSize, native.controlSize, file: file, line: line)
            XCTAssertTrue(slider.isContinuous, file: file, line: line)
            XCTAssertEqual(slider.frame.height, native.intrinsicContentSize.height, accuracy: 1, file: file, line: line)
            XCTAssertGreaterThan(rect.width, 100, file: file, line: line)
            XCTAssertEqual(rect.minX, firstRect.minX, accuracy: 1, file: file, line: line)
            XCTAssertEqual(rect.maxX, firstRect.maxX, accuracy: 1, file: file, line: line)
            XCTAssertEqual(icons.count, 2, file: file, line: line)
            let roles = NSAccessibility.unignoredChildren(from: [track])
                .compactMap { ($0 as? NSAccessibilityProtocol)?.accessibilityRole() }
            XCTAssertEqual(roles, [.slider], file: file, line: line)
            for icon in icons {
                XCTAssertNotNil(icon.image, file: file, line: line)
                XCTAssertEqual(icon.frame.midY, slider.frame.midY, accuracy: 1, file: file, line: line)
            }
        }
    }
}
