import AppKit
import NookDesign

/// 고른 영역 옆의 도구 막대. 쓰는 순서대로 둔다:
/// 사각형 · 채우기 | 직선 · 화살표 · 텍스트 · 펜 | 색 | 실행 취소 · 다시 실행 | 설정 | 핀 · 저장 · 복사.
/// 캡처를 끝내는 버튼 셋이 끝이고 그중 가장 자주 쓰는 복사가 맨 끝이다. 설정은 그 앞이다(docs/design/screens.md). 취소는 Esc 로만 한다.
/// 펜은 마우스로 그리기 불편해 가장 적게 쓰므로 표시 도구의 마지막이다.
/// 바탕은 시스템 밝기와 관계없이 회색이고, 톱니바퀴를 누르면 아래로 이어지는 설정 줄에서 밝기와 불투명도를 바꾼다. 뒤에 무엇이 있어도 아이콘이 또렷하게 보인다.
final class CaptureToolbar: NSView {
    struct Handlers {
        let pick: (MarkupTool) -> Void
        let toggleFill: () -> Void
        let pickColor: (MarkupColor) -> Void
        let undo: () -> Void
        let redo: () -> Void
        let act: (CaptureView.Action) -> Void
        /// 설정 줄이 열리거나 닫혀 높이가 바뀌었다.
        let resized: () -> Void
    }

    struct Status {
        let tool: MarkupTool?
        /// nil 이면 채우거나 비울 사각형이 없다.
        let filled: Bool?
        let color: MarkupColor
        let canUndo: Bool
        let canRedo: Bool
    }

    private static let fillLabel = "채우기 · 비우기 (Space)"

    private let handlers: Handlers
    private var toolButtons: [(MarkupTool, NSButton)] = []
    private var colorButtons: [(MarkupColor, NSButton)] = []
    private var fillButton = NSButton()
    private var undoButton = NSButton()
    private var redoButton = NSButton()
    private var settingsButton = NSButton()
    private var bar = NSStackView()
    private var settings: ToolbarSettings?
    private var status: Status?
    private var style = ToolbarStyle.load() {
        didSet { applyStyle() }
    }

    /// 설정 윈도우의 미리보기가 바꾼 값을 바로 보인다.
    func apply(_ style: ToolbarStyle) { self.style = style }

    init(_ handlers: Handlers) {
        self.handlers = handlers
        super.init(frame: .zero)
        toolButtons = [
            (.box, button("rectangle", "사각형", #selector(pickBox))),
            (.line, button("line.diagonal", "직선", #selector(pickLine))),
            (.arrow, button("arrow.up.right", "화살표", #selector(pickArrow))),
            (.text, button("textformat", "텍스트", #selector(pickText))),
            (.pen, button("pencil.tip", "펜", #selector(pickPen))),
        ]
        fillButton = button("square.lefthalf.filled", Self.fillLabel, #selector(flipFill))
        undoButton = button("arrow.uturn.backward", "실행 취소 (⌘Z)", #selector(undoLast))
        redoButton = button("arrow.uturn.forward", "다시 실행 (⇧⌘Z)", #selector(redoLast))
        settingsButton = button(ActionIcon.settings.rawValue, "도구 막대 설정", #selector(flipSettings))
        colorButtons = MarkupColor.allCases.map { color in
            let swatch = button(nil, color.name, #selector(pickColor), width: 20)
            swatch.tag = color.rawValue
            return (color, swatch)
        }
        let groups: [[NSView]] = [
            [toolButtons[0].1, fillButton],
            toolButtons.dropFirst().map(\.1),
            colorButtons.map(\.1),
            [undoButton, redoButton],
            [settingsButton],
            [button("pin", "화면 위에 고정", #selector(pin)), button("square.and.arrow.down", "저장 (⌘S)", #selector(save)),
             button("doc.on.doc", "복사 (Return)", #selector(copyImage))],
        ]
        var views: [NSView] = []
        for group in groups { views += (views.isEmpty ? [] : [separator()]) + group }
        let stack = NSStackView(views: views)
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 6, bottom: 4, right: 6)
        // 크기는 바뀌지 않으므로 내용에 맞춰 한 번 정한다.
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        setFrameSize(stack.frame.size)
        addSubview(stack)
        bar = stack
        applyStyle()
    }

    private func applyStyle() {
        appearance = NSAppearance(named: style.isDark ? .darkAqua : .aqua)
        if let status { show(status) }
        needsDisplay = true
    }

    var showsSettings: Bool { settings != nil }

    @objc private func flipSettings() { setSettings(shown: !showsSettings) }

    /// 설정 줄을 도구 막대 아래에 잇는다. 같은 바탕 위에 가로선으로만 나눈다.
    func setSettings(shown: Bool) {
        guard shown != showsSettings else { return }
        settings?.removeFromSuperview()
        settings = shown ? ToolbarSettings(width: bar.frame.width, style: style) { [weak self] style in
            style.save()
            self?.style = style
        } : nil
        if let settings { addSubview(settings) }
        let extra = shown ? ToolbarSettings.height : 0
        setFrameSize(NSSize(width: bar.frame.width, height: bar.frame.height + extra))
        bar.setFrameOrigin(NSPoint(x: 0, y: extra))
        settingsButton.contentTintColor = shown ? .controlAccentColor : nil
        needsDisplay = true
        handlers.resized()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 를 쓰지 않는다") }

    func show(_ status: Status) {
        self.status = status
        for (kind, button) in toolButtons { button.contentTintColor = kind == status.tool ? .controlAccentColor : nil }
        for (color, button) in colorButtons { button.image = Self.swatch(color, isPicked: color == status.color, onDark: style.isDark) }
        fillButton.isEnabled = status.filled != nil
        fillButton.image = NSImage(systemSymbolName: status.filled == true ? "square.fill" : "square.lefthalf.filled",
                                   accessibilityDescription: Self.fillLabel)
        fillButton.contentTintColor = status.filled == true ? .controlAccentColor : nil
        undoButton.isEnabled = status.canUndo
        redoButton.isEnabled = status.canRedo
    }

    override func draw(_ dirtyRect: NSRect) {
        // 모서리 · 테두리는 Nook 카드와 같은 토큰이다 (#1552).
        let radius = SurfaceStyle.cornerRadius, inset = SurfaceStyle.borderWidth / 2
        style.fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        NSColor.labelColor.withAlphaComponent(SurfaceStyle.borderOpacity).setStroke()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: inset, dy: inset), xRadius: radius - inset, yRadius: radius - inset)
        border.lineWidth = SurfaceStyle.borderWidth
        border.stroke()
    }

    private static func swatch(_ color: MarkupColor, isPicked: Bool, onDark: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            color.value.setFill()
            let dot = NSBezierPath(ovalIn: rect.insetBy(dx: 4, dy: 4))
            dot.fill()
            if onDark {   // 검정이 어두운 바탕에 묻히지 않게 한다.
                NSColor(white: 1, alpha: 0.45).setStroke()
                dot.stroke()
            }
            if isPicked {
                let ring = NSBezierPath(ovalIn: rect.insetBy(dx: 1.5, dy: 1.5))
                ring.lineWidth = 1.5
                NSColor(white: onDark ? 1 : 0, alpha: 0.85).setStroke()
                ring.stroke()
            }
            return true
        }
        image.accessibilityDescription = color.name
        return image
    }

    /// 도구 막대 빈자리를 눌러도 영역을 다시 고르지 않게 한다.
    override func mouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    private func button(_ symbol: String?, _ label: String, _ action: Selector, width: CGFloat = 28) -> NSButton {
        let image = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: label) } ?? NSImage()
        let button = HoverButton()
        button.title = ""
        button.image = image
        button.imagePosition = .imageOnly
        button.target = self
        button.action = action
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.widthAnchor.constraint(equalToConstant: width).isActive = true
        button.heightAnchor.constraint(equalToConstant: 26).isActive = true
        return button
    }

    private func separator() -> NSView {
        let box = NSBox()
        box.boxType = .separator
        box.widthAnchor.constraint(equalToConstant: 1).isActive = true
        box.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return box
    }

    @objc private func pickBox() { handlers.pick(.box) }
    @objc private func pickLine() { handlers.pick(.line) }
    @objc private func pickArrow() { handlers.pick(.arrow) }
    @objc private func pickText() { handlers.pick(.text) }
    @objc private func pickPen() { handlers.pick(.pen) }
    @objc private func flipFill() { handlers.toggleFill() }
    @objc private func pickColor(_ sender: NSButton) {
        if let color = MarkupColor(rawValue: sender.tag) { handlers.pickColor(color) }
    }
    @objc private func undoLast() { handlers.undo() }
    @objc private func redoLast() { handlers.redo() }
    @objc private func pin() { handlers.act(.pin) }
    @objc private func save() { handlers.act(.save) }
    @objc private func copyImage() { handlers.act(.copy) }
}
