import CoreGraphics

/// 호버 공통 디자인 (#1488). Nook 과 Nook Capture 는 화면을 그리는 방식(SwiftUI · AppKit)이 달라 부품은 따로 두고 값은 여기 하나를 쓴다.
/// 테두리 없는 버튼에 마우스를 올린 동안 글자 색을 옅게 깐 둥근 배경이 바로 보인다(애니메이션 없음). 누를 수 없는 버튼에는 보이지 않는다.
public enum HoverStyle {
    public static let opacity: CGFloat = 0.14
    public static let cornerRadius: CGFloat = 5
}
