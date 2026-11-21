import AppKit
import QuartzCore

enum SliderGlassFeedback {
    case subtle
    case strong

    static let strongPreviewOption = "--strong-slider-glass"
    private static let fadeStart = 60.0
    private static let fullGlassThreshold = 67.0

    static var preview: Self {
        CommandLine.arguments.contains(strongPreviewOption) ? .strong : .subtle
    }

    var pressedFill: CGFloat {
        switch self {
        case .subtle: 0.68
        case .strong: 0.20
        }
    }

    func whiteFill(at value: Double) -> CGFloat {
        let displayedValue = value.rounded()
        guard displayedValue < Self.fullGlassThreshold else { return 0 }
        let progress = max(0, displayedValue - Self.fadeStart) / (Self.fullGlassThreshold - Self.fadeStart)
        let blend = CGFloat(progress * progress * (3 - 2 * progress))
        return pressedFill * (1 - blend)
    }
}

@available(macOS 26.0, *)
final class GlassFeedbackSlider: NSSlider {
    private final class SliderCell: NSSliderCell {
        var showsNativeKnob = true
        private let alignedTrackCell: NSSliderCell = {
            let cell = NSSliderCell()
            cell.minValue = 0
            cell.maxValue = 1
            return cell
        }()

        override func drawBar(inside rect: NSRect, flipped: Bool) {
            guard !showsNativeKnob, rect.width > 0 else {
                super.drawBar(inside: rect, flipped: flipped)
                return
            }
            alignedTrackCell.controlSize = controlSize
            alignedTrackCell.isEnabled = isEnabled
            alignedTrackCell.isHighlighted = isHighlighted
            let direction = controlView?.userInterfaceLayoutDirection ?? userInterfaceLayoutDirection
            let knobCenter = knobRect(flipped: flipped).midX
            let filledWidth = direction == .rightToLeft ? rect.maxX - knobCenter : knobCenter - rect.minX
            alignedTrackCell.userInterfaceLayoutDirection = direction
            alignedTrackCell.doubleValue = filledWidth / rect.width
            alignedTrackCell.controlView = controlView
            defer { alignedTrackCell.controlView = nil }
            alignedTrackCell.drawBar(inside: rect, flipped: flipped)
        }

        override func drawKnob(_ knobRect: NSRect) {
            if showsNativeKnob { super.drawKnob(knobRect) }
        }

        override func drawKnob() {
            if showsNativeKnob { super.drawKnob() }
        }
    }

    private final class GlassKnob: NSGlassEffectView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    private let sliderCell = SliderCell()
    private let glass = GlassKnob()
    private let fill = NSView()
    private let feedback: SliderGlassFeedback
    private static let fillAnimationKey = "glassWhiteFill"
    private var releaseTimer: Timer?
    private var isTrackingGlassFeedback = false
    private var pressedFillTarget: CGFloat?

    init(value: Double, range: ClosedRange<Double>, feedback: SliderGlassFeedback) {
        self.feedback = feedback
        super.init(frame: .zero)
        cell = sliderCell
        minValue = range.lowerBound
        maxValue = range.upperBound
        doubleValue = value

        fill.wantsLayer = true
        fill.layer?.backgroundColor = NSColor.white.cgColor
        fill.setAccessibilityElement(false)
        glass.style = .clear
        glass.contentView = fill
        glass.setAccessibilityElement(false)
        glass.isHidden = true
        addSubview(glass)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var doubleValue: Double {
        didSet {
            if isTrackingGlassFeedback {
                updateTrackedGlass()
            } else if !glass.isHidden {
                positionGlass()
            }
        }
    }

    override func layout() {
        super.layout()
        if !glass.isHidden { positionGlass() }
    }

    override func mouseDown(with event: NSEvent) {
        releaseTimer?.invalidate()
        releaseTimer = nil
        pressedFillTarget = nil
        let workspace = NSWorkspace.shared
        guard isEnabled, !workspace.accessibilityDisplayShouldReduceTransparency,
              !sliderCell.knobRect(flipped: isFlipped).isEmpty else {
            if !glass.isHidden { restoreNativeKnob() }
            super.mouseDown(with: event)
            return
        }

        isTrackingGlassFeedback = true
        updateTrackedGlass()

        super.mouseDown(with: event)
        isTrackingGlassFeedback = false
        guard !glass.isHidden else { return }

        guard !workspace.accessibilityDisplayShouldReduceMotion else {
            restoreNativeKnob()
            return
        }
        let duration: TimeInterval = 0.16
        setWhiteFill(to: 1, duration: duration)
        let timer = Timer(timeInterval: duration, repeats: false) { [weak self] _ in
            self?.restoreNativeKnob()
        }
        releaseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    private func updateTrackedGlass() {
        let target = feedback.whiteFill(at: doubleValue)
        positionGlass()
        if glass.isHidden {
            glass.isHidden = false
            sliderCell.showsNativeKnob = false
            needsDisplay = true
        }
        if pressedFillTarget != target {
            let duration = pressedFillTarget == nil && target > 0 ? 0.12 : 0
            setWhiteFill(to: target, duration: duration)
        }
        pressedFillTarget = target
    }

    private func restoreNativeKnob() {
        releaseTimer?.invalidate()
        releaseTimer = nil
        pressedFillTarget = nil
        glass.isHidden = true
        sliderCell.showsNativeKnob = true
        setWhiteFill(to: 1)
        needsDisplay = true
    }

    private func positionGlass() {
        let rect = sliderCell.knobRect(flipped: isFlipped)
        glass.frame = rect
        glass.cornerRadius = rect.height / 2
    }

    private func setWhiteFill(to opacity: CGFloat, duration: TimeInterval = 0) {
        guard let layer = fill.layer else { return }
        let previous = layer.presentation()?.opacity ?? layer.opacity
        layer.removeAnimation(forKey: Self.fillAnimationKey)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = Float(opacity)
        CATransaction.commit()
        if duration > 0 && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = previous
            animation.toValue = layer.opacity
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(animation, forKey: Self.fillAnimationKey)
        }
    }
}
