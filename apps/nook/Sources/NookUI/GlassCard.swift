import SwiftUI

/// 카드. 모든 화면의 묶음은 이 카드에 담는다 (#1426, #1474).
/// 재질은 이 부품 한 곳에서만 정한다. 반투명 재질과 옅은 테두리를 쓴다.
/// 시스템 유리 효과(glassEffect)는 쓰지 않는다. 유리는 컨트롤 · 내비게이션 층의 재질이라 내용 카드에 걸면
/// 뒤 화면을 비추고, 윈도우 크기가 바뀔 때 카드 배경이 사라지며 뒤의 글자가 비쳤다 (#1474).
public struct GlassCard<Content: View>: View {
    let content: Content

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        let stack = VStack(alignment: .leading, spacing: Space.row) {
            content
        }
        .padding(Space.card)
        .frame(maxWidth: .infinity, alignment: .leading)

        stack
            .background(.ultraThinMaterial, in: shape)
            .overlay(shape.strokeBorder(Palette.cardBorder, lineWidth: Palette.cardBorderWidth))
    }
}
