import CoreGraphics

/// 상단 바 팝오버를 말풍선으로 띄울 자리 (#1396). 꼬리 끝이 상단 바 아이콘 바로 아래에 닿고, 패널이 화면 가장자리로 밀려도
/// 꼬리는 아이콘 가운데를 가리킨다. 좌표는 macOS 화면 좌표(아래가 0)다.
public struct BubbleLayout: Equatable {
    public static let arrowHeight: CGFloat = 10
    public static let arrowHalfWidth: CGFloat = 11
    public static let cornerRadius: CGFloat = 14
    public static let screenMargin: CGFloat = 8

    /// 패널 전체(꼬리 포함)의 화면 좌표.
    public let frame: CGRect
    /// 패널 왼쪽에서 꼬리 끝까지의 거리.
    public let arrowX: CGFloat

    /// anchor: 상단 바 아이콘의 화면 좌표, content: 본문 크기(꼬리 제외), visible: 화면의 보이는 영역.
    public init(anchor: CGRect, content: CGSize, visible: CGRect) {
        let width = content.width
        let height = content.height + Self.arrowHeight
        var x = anchor.midX - width / 2
        x = min(max(x, visible.minX + Self.screenMargin), visible.maxX - width - Self.screenMargin)
        frame = CGRect(x: x, y: anchor.minY - height, width: width, height: height)
        // 꼬리는 모서리 둥근 부분을 침범하지 않는 범위에서 아이콘 가운데를 가리킨다.
        let inset = Self.cornerRadius + Self.arrowHalfWidth
        arrowX = min(max(anchor.midX - x, inset), width - inset)
    }
}
