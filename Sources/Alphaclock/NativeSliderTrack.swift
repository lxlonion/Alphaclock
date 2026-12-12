import AppKit

final class NativeSliderTrack: NSStackView {
    enum Endpoints {
        case transparency
        case opacity
        case dialSize
        case textSize

        var symbols: (String, String) {
            switch self {
            case .transparency: ("circle.fill", "circle")
            case .opacity: ("circle", "circle.fill")
            case .dialSize: ("arrow.down.right.and.arrow.up.left", "arrow.up.left.and.arrow.down.right")
            case .textSize: ("textformat.size.smaller", "textformat.size.larger")
            }
        }
    }

    let slider: NSSlider
    var isEnabled: Bool {
        get { slider.isEnabled }
        set {
            slider.isEnabled = newValue
            for case let icon as NSImageView in arrangedSubviews {
                icon.contentTintColor = newValue ? .secondaryLabelColor : .disabledControlTextColor
            }
        }
    }

    init(value: Double, range: ClosedRange<Double>, endpoints: Endpoints,
         controlSize: NSControl.ControlSize = .regular, glassFeedback: SliderGlassFeedback? = nil) {
        if #available(macOS 26.0, *), let glassFeedback {
            slider = GlassFeedbackSlider(value: value, range: range, feedback: glassFeedback)
        } else {
            slider = NSSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                              target: nil, action: nil)
        }
        super.init(frame: .zero)
        orientation = .horizontal
        alignment = .centerY
        spacing = 6
        slider.controlSize = controlSize
        slider.isContinuous = true
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let (minimum, maximum) = endpoints.symbols
        for view in [Self.icon(minimum), slider, Self.icon(maximum)] {
            addArrangedSubview(view)
            setVisibilityPriority(.mustHold, for: view)
        }
        heightAnchor.constraint(greaterThanOrEqualToConstant: 24).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private static func icon(_ symbol: String) -> NSImageView {
        let view = NSImageView()
        view.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        view.symbolConfiguration = .init(pointSize: 13, weight: .regular)
        view.contentTintColor = .secondaryLabelColor
        view.setAccessibilityElement(false)
        view.cell?.setAccessibilityElement(false)
        view.widthAnchor.constraint(equalToConstant: 18).isActive = true
        return view
    }
}
