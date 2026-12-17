import AppKit

/// 한 가지 색으로 된 조각. 색은 그래픽 장치가 칠하고 마우스는 통과시킨다.
/// 화면 전체를 draw(_:) 로 칠하면 그것만으로 1초가 넘게 걸려 선택 화면이 늦게 뜬다. 화면만 한 조각은 모두 이것으로 만든다.
final class ColorPatch: NSView {
    private let fill: NSColor
    private let border: NSColor?
    private let isRound: Bool

    init(fill: NSColor, border: NSColor? = nil, isRound: Bool = false) {
        self.fill = fill
        self.border = border
        self.isRound = isRound
        super.init(frame: .zero)
        wantsLayer = true
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = border?.cgColor
        layer?.borderWidth = border == nil ? 0 : 1
        layer?.cornerRadius = isRound ? bounds.width / 2 : 0
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 자리를 정한다. nil 이거나 비었으면 숨긴다.
    func place(_ rect: CGRect?) {
        guard let rect, !rect.isEmpty else {
            isHidden = true
            return
        }
        frame = rect
        isHidden = false
    }
}

/// 표시를 그리는 자리. 고른 영역만 하고, 좌표는 화면과 같다.
final class MarkupCanvas: NSView {
    private var markups: [Markup] = []

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { markups.forEach { $0.draw() } }

    func show(_ markups: [Markup], in selection: CGRect?) {
        guard let selection, !markups.isEmpty else {
            isHidden = true
            return
        }
        isHidden = false
        if frame == selection, self.markups == markups { return }
        self.markups = markups
        frame = selection
        setBoundsOrigin(selection.origin)
        clipsToBounds = true   // 영역 밖으로 넘친 표시는 결과에 없으므로 보이지 않게 한다.
        needsDisplay = true
    }
}

/// 고르기 전에 보이는 안내. 글자 크기만 한 자리에만 그린다.
final class HintLabel: NSView {
    private let text: NSAttributedString
    /// 그림자가 번지는 만큼 둔 여백.
    private static let margin: CGFloat = 12

    init(_ string: String) {
        // 워터마크처럼 흐린 흰 글씨다. 밝은 화면에서도 윤곽이 남도록 번진 그림자만 옅게 둔다.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor(white: 0, alpha: 0.4)
        shadow.shadowBlurRadius = 8
        text = NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.8),
            .kern: 0.5, .shadow: shadow,
        ])
        let size = text.size()
        super.init(frame: CGRect(x: 0, y: 0, width: ceil(size.width) + Self.margin * 2, height: ceil(size.height) + Self.margin * 2))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) { text.draw(at: CGPoint(x: Self.margin, y: Self.margin)) }
}

extension NSCursor {
    /// 옮길 수 있음을 보이는 네 방향 화살표. macOS 가 공개한 커서에는 없어 직접 그린다.
    static let moveAllDirections: NSCursor = {
        let side: CGFloat = 24
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let arrows = NSBezierPath()
            for quarter in 0..<4 {
                // 가운데에서 위로 뻗은 화살표 하나를 네 번 돌린다.
                let arrow = NSBezierPath()
                let points = [(-1.0, 0.0), (-1, 6), (-3.5, 6), (0, 10), (3.5, 6), (1, 6), (1, 0)].map { NSPoint(x: $0.0, y: $0.1) }
                arrow.move(to: points[0])
                points.dropFirst().forEach { arrow.line(to: $0) }
                arrow.close()
                var turn = AffineTransform(translationByX: side / 2, byY: side / 2)
                turn.rotate(byDegrees: CGFloat(quarter) * 90)
                arrow.transform(using: turn)
                arrows.append(arrow)
            }
            arrows.lineWidth = 2.5
            arrows.lineJoinStyle = .round
            NSColor.white.setStroke()
            arrows.stroke()
            NSColor.black.setFill()
            arrows.fill()
            NSBezierPath(rect: NSRect(x: side / 2 - 1, y: side / 2 - 1, width: 2, height: 2)).fill()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }()
}
