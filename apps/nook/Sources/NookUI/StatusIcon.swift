import AppKit
import NookModules

/// 상단 바 아이콘. 앱 아이콘과 같은 표식(NookMark)을 한 색 템플릿으로 그린다 (#1488). 밝기 · 강조 색은 macOS 가 입힌다.
public enum StatusIcon {
    public static func make() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: rect.width, y: rect.height)
            context.setLineWidth(NookMark.lineWidth)
            context.setLineJoin(.round)
            context.addPath(NookMark.outerArch())
            context.strokePath()
            context.addPath(NookMark.innerArch())
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Nook"
        return image
    }
}
