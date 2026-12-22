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

/// 앱 그림의 작은 기호 (#1552). 탭 같은 작은 자리에서 앱 아이콘과 같은 그림(AppGlyph)을 한 색 템플릿으로 그린다.
/// SF Symbols 로 비슷한 기호를 고르면 모양 · 방향이 앱 아이콘과 갈린다.
public enum AppGlyphIcon {
    private static var cache: [String: NSImage] = [:]

    public static func make(_ module: Module, side: CGFloat = AppGlyphIcon.side) -> NSImage? {
        let key = "\(module.id)-\(side)"
        if let cached = cache[key] { return cached }
        guard let glyph = AppGlyph.of(module)?.centered() else { return nil }
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.scaleBy(x: rect.width, y: rect.height)
            context.setLineWidth(AppIconStyle.lineWidth * 1.4)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            context.addPath(glyph.line)
            context.strokePath()
            context.addPath(glyph.dot)
            context.fillPath()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = module.name
        cache[key] = image
        return image
    }

    /// 탭 글자 옆 기호의 한 변. 본문 글자 높이와 비슷하다.
    public static let side: CGFloat = 15
}
