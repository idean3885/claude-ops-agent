import SwiftUI

/// 스크롤 영역 (#1552). 화면의 스크롤은 모두 이 부품이다. 스크롤 막대는 숨겨, 막대가 자리를 차지하지 않아
/// 같은 내용을 스크롤 안팎으로 옮겨도(헤더 고정 전환) 폭이 바뀌지 않는다.
/// 위아래에 이어지는 내용을 알리는 가장자리 그라데이션은 다음 릴리즈에서 다시 만든다. 마스크로 만든 후보는 화면에 보이지 않았고,
/// 그 안의 시스템 버튼 테두리가 그려지지 않았다.
public struct ScrollArea<Content: View>: View {
    private let content: Content

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        ScrollView(showsIndicators: false) { content }
    }
}
