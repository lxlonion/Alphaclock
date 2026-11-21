import AppKit
import QuartzCore
import XCTest
import ClockCore
@testable import FloatingClock

final class NativeSliderLayoutTests: XCTestCase {
    func testGlassFeedbackIsLimitedToTransparencyAndNumeralOpacity() {
        _ = NSApplication.shared
        let settings = AdvancedSettingsWindowController(settings: ClockSettings())
        let menu = MenuController(settings: ClockSettings(), includeStatusItem: false)
        let transparencySliders = [settings.transparencyRow, settings.contentTransparencyRow,
                                   settings.backgroundTransparencyRow, settings.minuteOpacityRow].map(\.slider)
            + [menu.transparencyView, menu.contentTransparencyView, menu.backgroundTransparencyView].map(\.slider)
        for slider in transparencySliders {
            if #available(macOS 26.0, *) {
                XCTAssertTrue(slider is GlassFeedbackSlider, slider.accessibilityLabel() ?? "")
            } else {
                XCTAssertTrue(type(of: slider) == NSSlider.self, slider.accessibilityLabel() ?? "")
            }
        }
        for slider in [settings.faceSizeRow, settings.minuteSizeRow].map(\.slider) {
            XCTAssertTrue(type(of: slider) == NSSlider.self, slider.accessibilityLabel() ?? "")
        }
    }

    func testGlassFeedbackEasesContinuouslyFromZeroToFullGlassAt76Percent() {
        for feedback in [SliderGlassFeedback.subtle, .strong] {
            let samples = (0...76).map { feedback.whiteFill(at: Double($0)) }
            XCTAssertEqual(samples[0], feedback.pressedFill)
            XCTAssertEqual(samples[38], feedback.pressedFill / 2, accuracy: 0.00001)
            for (before, after) in zip(samples, samples.dropFirst()) {
                XCTAssertGreaterThan(before, after)
                XCTAssertLessThan(before - after, feedback.pressedFill * 0.02)
            }
            XCTAssertLessThan(feedback.whiteFill(at: 75.5), samples[75])
            XCTAssertGreaterThan(feedback.whiteFill(at: 75.5), 0)
            for value in [76.0, 90, 100] {
                XCTAssertEqual(feedback.whiteFill(at: value), 0)
            }
        }
    }

    func testGlassFeedbackFollowsNativeTrackClickAndRestoresNativeKnobOnRelease() throws {
        guard #available(macOS 26.0, *) else {
            throw XCTSkip("Liquid Glass requires macOS 26 or later.")
        }
        let app = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        let controller = AdvancedSettingsWindowController(settings: ClockSettings())
        let window = try XCTUnwrap(controller.window)
        let slider = try XCTUnwrap(controller.transparencyRow.slider as? GlassFeedbackSlider)
        let glass = try XCTUnwrap(slider.subviews.compactMap { $0 as? NSGlassEffectView }.first)
        let mask = try XCTUnwrap(glass.contentView?.layer)
        let cell = try XCTUnwrap(slider.cell as? NSSliderCell)
        XCTAssertTrue(glass.isHidden)
        XCTAssertLessThan(SliderGlassFeedback.strong.pressedFill, SliderGlassFeedback.subtle.pressedFill)

        window.contentView?.layoutSubtreeIfNeeded()
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let initial = slider.doubleValue
        let knob = cell.knobRect(flipped: slider.isFlipped)
        var changes: [(value: Double, knobX: CGFloat, glassX: CGFloat)] = []
        var checkedFullGlass = false
        var checkedTrackAlignment = false
        controller.onSettingsChanged = { settings in
            if !checkedFullGlass {
                checkedFullGlass = true
                let feedback = SliderGlassFeedback.preview
                for value in [20.0, 40.0, 60.0, 67.0, 75.0, 76.0, 90.0, 67.0, 40.0] {
                    controller.transparencyRow.update(value)
                    XCTAssertFalse(glass.isHidden, "Value \(value)")
                    let expected = feedback.whiteFill(at: value)
                    XCTAssertEqual(mask.opacity, Float(expected), accuracy: 0.00001, "Value \(value)")
                    if expected == 0 {
                        XCTAssertTrue(mask.animationKeys()?.isEmpty ?? true)
                    } else if value == 60 {
                        let animations = (mask.animationKeys() ?? []).compactMap { mask.animation(forKey: $0) as? CABasicAnimation }
                        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                            XCTAssertTrue(animations.isEmpty)
                        } else {
                            XCTAssertTrue(animations.contains { $0.keyPath == "opacity" && $0.duration > 0 && $0.duration < 0.12 })
                        }
                    }
                    XCTAssertEqual(glass.frame.midX, cell.knobRect(flipped: slider.isFlipped).midX, accuracy: 1)
                }
                controller.transparencyRow.update(settings.transparency)
            }
            if !checkedTrackAlignment {
                checkedTrackAlignment = true
                let originalDirection = slider.userInterfaceLayoutDirection
                for direction in [NSUserInterfaceLayoutDirection.leftToRight, .rightToLeft] {
                    slider.userInterfaceLayoutDirection = direction
                    for value in [20.0, 45.0, 80.0] {
                        controller.transparencyRow.update(value)
                        do {
                            try self.assertTrackFillsToKnobCenter(slider, cell: cell)
                        } catch {
                            XCTFail("Could not draw track at \(value): \(error)")
                        }
                    }
                }
                slider.userInterfaceLayoutDirection = originalDirection
                controller.transparencyRow.update(settings.transparency)
            }
            if !glass.isHidden {
                changes.append((settings.transparency, cell.knobRect(flipped: slider.isFlipped).midX, glass.frame.midX))
            }
        }

        func event(_ type: NSEvent.EventType, at point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                            timestamp: ProcessInfo.processInfo.systemUptime,
                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                            clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1))
        }
        for x in [slider.bounds.midX, slider.bounds.width * 0.62, slider.bounds.width * 0.70] {
            let point = slider.convert(NSPoint(x: x, y: knob.midY), to: nil)
            let down = try event(.leftMouseDown, at: point)
            let up = try event(.leftMouseUp, at: point)
            app.postEvent(up, atStart: true)
            slider.mouseDown(with: down)
            XCTAssertEqual(mask.opacity, 1)
        }

        let first = try XCTUnwrap(changes.first)
        let last = try XCTUnwrap(changes.last)
        XCTAssertTrue(checkedFullGlass)
        XCTAssertTrue(checkedTrackAlignment)
        XCTAssertGreaterThan(first.value, initial)
        XCTAssertGreaterThan(first.glassX, knob.midX)
        XCTAssertGreaterThan(last.value, first.value)
        XCTAssertGreaterThan(last.glassX, first.glassX)
        for change in changes {
            XCTAssertEqual(change.glassX, change.knobX, accuracy: 1)
        }

        let restored = expectation(description: "Native knob returns during menu event tracking")
        let check = Timer(timeInterval: 0.3, repeats: false) { _ in
            XCTAssertTrue(glass.isHidden)
            restored.fulfill()
        }
        RunLoop.main.add(check, forMode: .eventTracking)
        let deadline = Date(timeIntervalSinceNow: 1)
        while check.isValid && Date() < deadline {
            RunLoop.main.run(mode: .eventTracking, before: deadline)
        }
        wait(for: [restored], timeout: 2)
    }

    private func assertTrackFillsToKnobCenter(_ slider: NSSlider, cell: NSSliderCell,
                                             file: StaticString = #filePath, line: UInt = #line) throws {
        let rect = cell.barRect(flipped: slider.isFlipped)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(ceil(slider.bounds.width)), pixelsHigh: Int(ceil(slider.bounds.height)),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        slider.effectiveAppearance.performAsCurrentDrawingAppearance {
            cell.drawBar(inside: rect, flipped: slider.isFlipped)
        }

        let knobCenter = Int(cell.knobRect(flipped: slider.isFlipped).midX.rounded())
        let y = bitmap.pixelsHigh - 1 - Int(rect.midY)
        func color(at x: Int) throws -> NSColor {
            try XCTUnwrap(bitmap.colorAt(x: x, y: y), file: file, line: line)
        }
        let left = try color(at: Int(rect.minX) + 8)
        let right = try color(at: Int(rect.maxX) - 8)
        XCTAssertNotEqual(left, right, file: file, line: line)
        XCTAssertEqual(try color(at: knobCenter - 4), left, file: file, line: line)
        XCTAssertEqual(try color(at: knobCenter + 4), right, file: file, line: line)
        let fillsFromRight = slider.userInterfaceLayoutDirection == .rightToLeft
        let filled = fillsFromRight ? right : left
        let empty = fillsFromRight ? left : right
        XCTAssertGreaterThan(filled.alphaComponent, empty.alphaComponent, file: file, line: line)
    }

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

    func testMenuEmphasizesTheMainSliderWithoutChangingTrackSizeOrAlignment() throws {
        _ = NSApplication.shared
        let controller = MenuController(settings: ClockSettings(), includeStatusItem: false)
        let rows = [controller.transparencyView, controller.contentTransparencyView, controller.backgroundTransparencyView]
        for row in rows {
            row.layoutSubtreeIfNeeded()
            let track = try XCTUnwrap(row.slider.superview as? NativeSliderTrack)
            XCTAssertTrue(row.bounds.contains(track.frame))
            XCTAssertGreaterThan(row.bounds.height, track.frame.height)
        }
        try assertAlignedTracks(rows.map(\.slider), in: nil, firstSize: .large)

        if #available(macOS 26.0, *) {
            let primary = rows[0].slider
            let secondary = rows[1].slider
            let primaryCell = try XCTUnwrap(primary.cell as? NSSliderCell)
            let secondaryCell = try XCTUnwrap(secondary.cell as? NSSliderCell)
            XCTAssertEqual(primaryCell.barRect(flipped: primary.isFlipped).size,
                           secondaryCell.barRect(flipped: secondary.isFlipped).size)
            let primaryKnob = primaryCell.knobRect(flipped: primary.isFlipped)
            let secondaryKnob = secondaryCell.knobRect(flipped: secondary.isFlipped)
            XCTAssertGreaterThan(primaryKnob.width, secondaryKnob.width)
            XCTAssertGreaterThan(primaryKnob.height, secondaryKnob.height)
        }
    }

    private func assertAlignedTracks(_ sliders: [NSSlider], in ancestor: NSView?,
                                     firstSize: NSControl.ControlSize = .regular,
                                     file: StaticString = #filePath, line: UInt = #line) throws {
        let native = NSSlider(value: 0, minValue: 0, maxValue: 90, target: nil, action: nil)
        let first = try XCTUnwrap(sliders.first, file: file, line: line)
        let firstRect = first.convert(first.bounds, to: ancestor)
        for (index, slider) in sliders.enumerated() {
            native.controlSize = index == 0 ? firstSize : .regular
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
            let sliderAlignment = slider.alignmentRect(forFrame: slider.frame)
            for icon in icons {
                XCTAssertNotNil(icon.image, file: file, line: line)
                let iconAlignment = icon.alignmentRect(forFrame: icon.frame)
                XCTAssertEqual(iconAlignment.midY, sliderAlignment.midY, accuracy: 1, file: file, line: line)
            }
        }
    }
}
