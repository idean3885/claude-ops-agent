import CoreGraphics

/// 떠 있는 면(카드 · 토스트 · 캡처 도구 막대)의 테두리 공통 디자인 (#1552). Nook 은 SwiftUI, Nook Capture 는 AppKit 으로 그려
/// 부품은 따로 두고 값은 여기 하나를 쓴다. 모서리와 테두리가 앱마다 갈리면 같은 Nook 안의 화면으로 보이지 않는다.
public enum SurfaceStyle {
    /// 모서리 반지름.
    public static let cornerRadius: CGFloat = 12
    /// 테두리: 글자 색을 이 불투명도로 깐 선.
    public static let borderOpacity: CGFloat = 0.08
    public static let borderWidth: CGFloat = 1
}
