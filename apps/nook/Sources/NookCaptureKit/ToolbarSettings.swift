import AppKit

/// 도구 막대 아래에 이어지는 설정 줄: 밝기 · 불투명도 · 기본값으로. 톱니바퀴를 누를 때만 보인다.
final class ToolbarSettings: NSView {
    static let height: CGFloat = 34

    private let onChange: (ToolbarStyle) -> Void
    private let brightness: NSSlider
    private let opacity: NSSlider
    private let brightnessText = NSTextField(labelWithString: "")
    private let opacityText = NSTextField(labelWithString: "")

    init(width: CGFloat, style: ToolbarStyle, onChange: @escaping (ToolbarStyle) -> Void) {
        self.onChange = onChange
        brightness = Self.slider(ToolbarStyle.brightnessRange, "밝기")
        opacity = Self.slider(ToolbarStyle.opacityRange, "불투명도")
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        for slider in [brightness, opacity] {
            slider.target = self
            slider.action = #selector(slide)
        }
        for text in [brightnessText, opacityText] {
            text.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            text.widthAnchor.constraint(equalToConstant: 36).isActive = true
        }
        let reset = HoverButton()
        reset.isBordered = false
        reset.title = "기본값으로"
        reset.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        reset.target = self
        reset.action = #selector(restoreStandard)
        reset.widthAnchor.constraint(equalToConstant: ceil(reset.intrinsicContentSize.width) + 12).isActive = true
        reset.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let stack = NSStackView()
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 6)
        stack.frame = bounds
        stack.setViews([Self.label("밝기"), brightness, brightnessText, Self.label("불투명도"), opacity, opacityText], in: .leading)
        stack.setViews([reset], in: .trailing)
        stack.setCustomSpacing(14, after: brightnessText)
        addSubview(stack)
        show(style)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 를 쓰지 않는다") }

    /// 도구 막대와 설정을 나누는 가로선.
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.2).setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }

    private func show(_ style: ToolbarStyle) {
        brightness.doubleValue = Double(style.brightness)
        opacity.doubleValue = Double(style.opacity)
        brightnessText.stringValue = "\(Int((style.brightness * 100).rounded()))%"
        opacityText.stringValue = "\(Int((style.opacity * 100).rounded()))%"
    }

    private func change(to style: ToolbarStyle) {
        show(style)
        onChange(style)
    }

    @objc private func slide() {
        change(to: ToolbarStyle(brightness: CGFloat(brightness.doubleValue), opacity: CGFloat(opacity.doubleValue)))
    }

    @objc private func restoreStandard() { change(to: .standard) }

    private static func slider(_ range: ClosedRange<CGFloat>, _ label: String) -> NSSlider {
        let slider = NSSlider(value: Double(range.lowerBound), minValue: Double(range.lowerBound), maxValue: Double(range.upperBound),
                              target: nil, action: nil)
        slider.controlSize = .small
        // 초점을 가져가면 Return(복사) · Esc 가 캡처 화면에 닿지 않는다.
        slider.refusesFirstResponder = true
        slider.setAccessibilityLabel(label)
        slider.widthAnchor.constraint(equalToConstant: 90).isActive = true
        return slider
    }

    private static func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        return label
    }
}
