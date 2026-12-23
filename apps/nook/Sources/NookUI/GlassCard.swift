import SwiftUI

/// 카드. 모든 화면의 묶음은 이 카드에 담는다 (#1426, #1474).
/// 재질은 이 부품 한 곳에서만 정한다. 유리 바탕(GlassBackdrop) 위에 흰빛 유리 한 장을 얹고, 위쪽 가장자리의 빛과 옅은 그림자로 떠 보이게 한다 (#1571).
/// 시스템 유리 효과(glassEffect)는 쓰지 않는다. 유리는 컨트롤 · 내비게이션 층의 재질이라 내용 카드에 걸면
/// 뒤 화면을 비추고, 윈도우 크기가 바뀔 때 카드 배경이 사라지며 뒤의 글자가 비쳤다 (#1474).
public struct GlassCard<Content: View>: View {
    let content: Content
    @Environment(\.colorScheme) private var scheme

    public init(@ViewBuilder content: () -> Content) { self.content = content() }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        let stack = VStack(alignment: .leading, spacing: Space.row) {
            content
        }
        .padding(Space.card)
        .frame(maxWidth: .infinity, alignment: .leading)

        stack
            .background {
                shape.fill(Palette.cardGlass(scheme))
                    .background(.ultraThinMaterial, in: shape)
                    .shadow(color: Palette.cardShadow, radius: Palette.cardShadowRadius, y: Palette.cardShadowOffset)
            }
            .overlay(shape.strokeBorder(Palette.cardBorder, lineWidth: Palette.cardBorderWidth))
            .overlay(shape.strokeBorder(LinearGradient(colors: [Palette.cardHighlight(scheme), .clear], startPoint: .top, endPoint: .center),
                                        lineWidth: Palette.cardBorderWidth))
    }
}
