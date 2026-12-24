import SwiftUI

/// 넘치면 다음 줄로 내려가는 줄. 특수문자 버튼처럼 폭이 제각각인 것을 늘어놓는다.
public struct WrapLayout: Layout {
    public init() {}

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, origin) in zip(subviews, place(subviews, width: bounds.width).origins) {
            view.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (origins: [CGPoint], size: CGSize) {
        var origins: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += line + Space.tight; line = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + Space.tight
            line = max(line, size.height)
            widest = max(widest, x - Space.tight)
        }
        return (origins, CGSize(width: widest, height: y + line))
    }
}
