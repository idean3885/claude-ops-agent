import AppKit
import NookDesign

/// 호버 공통 디자인(HoverStyle)을 따르는 테두리 없는 버튼.
final class HoverButton: NSButton {
    private(set) var isHovering = false {
        didSet { if oldValue != isHovering { needsDisplay = true } }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        // 캡처 화면은 다른 앱이 앞에 있을 때도 뜨므로 활성 상태를 가리지 않는다.
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    /// 올려 둔 채 도구 막대가 숨으면 벗어났다는 신호가 오지 않는다.
    override func viewDidHide() {
        super.viewDidHide()
        isHovering = false
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHovering, isEnabled {
            NSColor.labelColor.withAlphaComponent(HoverStyle.opacity).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: HoverStyle.cornerRadius, yRadius: HoverStyle.cornerRadius).fill()
        }
        super.draw(dirtyRect)
    }
}
