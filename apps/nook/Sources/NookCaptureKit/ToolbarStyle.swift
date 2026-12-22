import AppKit

/// 도구 막대의 회색 밝기와 불투명도. 사람이 도구 막대의 톱니바퀴에서 바꾸고 다음 캡처에도 쓴다 (#1488).
struct ToolbarStyle: Equatable {
    static let standard = ToolbarStyle(brightness: 0.74, opacity: 0.9)
    static let brightnessRange: ClosedRange<CGFloat> = 0.2...0.95
    /// 절반보다 비치면 뒤의 글자와 아이콘이 섞여 읽기 어렵다.
    static let opacityRange: ClosedRange<CGFloat> = 0.5...1
    /// 저장하는 곳. 테스트는 다른 곳으로 바꿔 사람의 설정을 건드리지 않는다.
    static var store = UserDefaults.standard

    private static let brightnessKey = "toolbarBrightness"
    private static let opacityKey = "toolbarOpacity"

    var brightness: CGFloat
    var opacity: CGFloat

    var fill: NSColor { NSColor(white: brightness, alpha: opacity) }
    /// 어두운 바탕이면 아이콘과 글자를 밝게 한다.
    var isDark: Bool { brightness < 0.5 }

    static func load() -> ToolbarStyle {
        func value(_ key: String, _ range: ClosedRange<CGFloat>, _ fallback: CGFloat) -> CGFloat {
            guard let saved = store.object(forKey: key) as? Double else { return fallback }
            return min(max(CGFloat(saved), range.lowerBound), range.upperBound)
        }
        return ToolbarStyle(brightness: value(brightnessKey, brightnessRange, standard.brightness),
                            opacity: value(opacityKey, opacityRange, standard.opacity))
    }

    func save() {
        Self.store.set(Double(brightness), forKey: Self.brightnessKey)
        Self.store.set(Double(opacity), forKey: Self.opacityKey)
    }
}
