import AppKit
import NookModules

/// 상단 바 아이콘. 앱 아이콘과 같은 표식(NookMark)을 한 색 템플릿으로 그린다 (#1488). 밝기 · 강조 색은 macOS 가 입힌다.
/// 켠 항목(CPU · 메모리)이 있으면 표식 오른쪽에 아이콘과 값을 함께 그린다 (#1562).
public enum StatusIcon {
    public static func make(_ sample: MetricSample? = nil, showing metrics: [Metric] = []) -> NSImage {
        let items = sample.map { sample in metrics.map { (metric: $0, text: sample.text($0)) } } ?? []
        let row = MenuBarLook.row(count: items.count)
        let attributes: [NSAttributedString.Key: Any] = [.font: row.font, .foregroundColor: NSColor.black]
        // 값이 바뀔 때마다 옆 아이콘들이 밀리지 않게, 폭은 가장 넓은 값에 맞춰 둔다.
        let textWidth = ceil(("88.8%" as NSString).size(withAttributes: attributes).width)
        let width = MenuBarLook.mark + (items.isEmpty ? 0 : MenuBarLook.gap + row.icon + row.gap + textWidth)
        let image = NSImage(size: NSSize(width: width, height: MenuBarLook.height), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            drawMark(in: CGRect(x: 0, y: (rect.height - MenuBarLook.mark) / 2, width: MenuBarLook.mark, height: MenuBarLook.mark), context)
            let rowHeight = rect.height / CGFloat(max(items.count, 1))
            for (index, item) in items.enumerated() {
                let middle = rect.height - rowHeight * (CGFloat(index) + 0.5)
                let icon = CGRect(x: MenuBarLook.mark + MenuBarLook.gap, y: middle - row.icon / 2, width: row.icon, height: row.icon)
                MonoGlyphStyle.draw(item.metric.glyph, in: icon, context)
                let text = item.text as NSString
                let size = text.size(withAttributes: attributes)
                // 숫자의 가운데(대문자 높이의 절반)를 아이콘의 가운데에 맞춘다.
                let baseline = middle - row.font.capHeight / 2
                text.draw(at: CGPoint(x: rect.width - size.width, y: baseline + row.font.descender), withAttributes: attributes)
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = (["Nook"] + items.map { "\($0.metric.name) \($0.text)" }).joined(separator: ", ")
        return image
    }

    private static func drawMark(in rect: CGRect, _ context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width, y: rect.height)
        context.setLineWidth(NookMark.lineWidth)
        context.setLineJoin(.round)
        context.addPath(NookMark.outerArch())
        context.strokePath()
        context.addPath(NookMark.innerArch())
        context.fillPath()
        context.restoreGState()
    }
}

/// 한 색 아이콘 (#1562). 앱 기호와 항목 아이콘이 같은 토큰(MonoGlyphStyle)으로 그려진다.
public enum MonoIcon {
    public static func make(_ glyph: AppGlyph, name: String, side: CGFloat = AppGlyphIcon.side) -> NSImage {
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            MonoGlyphStyle.draw(glyph, in: rect, context)
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = name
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
        guard let glyph = AppGlyph.of(module) else { return nil }
        let image = MonoIcon.make(glyph, name: module.name, side: side)
        cache[key] = image
        return image
    }

    /// 탭 글자 옆 기호의 한 변. 본문 글자 높이와 비슷하다.
    public static let side: CGFloat = 15
}
