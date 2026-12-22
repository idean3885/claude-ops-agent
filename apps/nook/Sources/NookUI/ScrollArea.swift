import SwiftUI

/// 스크롤 영역 (#1552). 화면의 스크롤은 모두 이 부품이다. 스크롤 막대는 숨겨, 막대가 자리를 차지하지 않아
/// 같은 내용을 스크롤 안팎으로 옮겨도(헤더 고정 전환) 폭이 바뀌지 않는다.
/// 위아래로 이어지는 내용이 있으면 그 가장자리에 그라데이션을 덧그린다 (#1558). 내용을 마스크로 깎으면 안의 시스템 버튼 테두리가
/// 그려지지 않아, 내용은 그대로 두고 위에 그리기만 한다. 클릭은 아래로 지나간다.
public struct ScrollArea<Content: View>: View {
    private let content: Content
    @State private var contentFrame = CGRect.zero
    @State private var visibleHeight: CGFloat = 0
    private let space = "ScrollArea"

    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        // 자리를 재는 GeometryReader 는 배경에만 둔다. 바깥을 감싸면 스크롤 영역이 내용 높이만큼 커지지 못한다.
        ScrollView(showsIndicators: false) {
            content
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ContentFrameKey.self, value: proxy.frame(in: .named(space)))
                })
        }
        .coordinateSpace(name: space)
        .onPreferenceChange(ContentFrameKey.self) { contentFrame = $0 }
        .background(GeometryReader { proxy in
            Color.clear
                .onAppear { visibleHeight = proxy.size.height }
                .onChange(of: proxy.size.height) { visibleHeight = $0 }
        })
        .overlay(alignment: .top) { shade(edges.hasMoreAbove, from: .top, to: .bottom) }
        .overlay(alignment: .bottom) { shade(edges.hasMoreBelow, from: .bottom, to: .top) }
    }

    private var edges: ScrollEdges { ScrollEdges(content: contentFrame, visibleHeight: visibleHeight) }

    @ViewBuilder
    private func shade(_ shown: Bool, from start: UnitPoint, to end: UnitPoint) -> some View {
        if shown {
            LinearGradient(colors: [Palette.scrollShade, Palette.scrollShade.opacity(0)], startPoint: start, endPoint: end)
                .frame(height: ScrollEdges.shadeHeight)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// 위아래로 이어지는 내용이 있는가. content 는 보이는 영역의 왼쪽 위를 원점으로 한 내용의 자리다.
public struct ScrollEdges: Equatable {
    public let hasMoreAbove: Bool
    public let hasMoreBelow: Bool
    public static let shadeHeight: CGFloat = 18
    /// 소수점 반올림으로 끝에서도 켜지지 않게 한다.
    private static let slack: CGFloat = 1

    public init(content: CGRect, visibleHeight: CGFloat) {
        hasMoreAbove = content.minY < -Self.slack
        hasMoreBelow = content.maxY > visibleHeight + Self.slack
    }
}

private struct ContentFrameKey: PreferenceKey {
    static let defaultValue = CGRect.zero
    /// 자리를 알리지 않는 자식은 기본값(0)을 낸다. 그대로 받으면 잰 자리를 덮어 그라데이션이 나오지 않는다.
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if next != defaultValue { value = next }
    }
}
