import CoreGraphics
import Foundation

/// 영역 선택의 계산. 좌표는 화면 왼쪽 위가 원점인 포인트다.
public enum CaptureGeometry {
    /// 이보다 작은 드래그는 잘못 누른 것으로 보고 고르지 않는다.
    static let minimumSide: CGFloat = 4

    /// 두 점을 마주 보는 꼭짓점으로 하는 사각형. 어느 방향으로 끌어도 같다.
    static func rect(from start: CGPoint, to end: CGPoint) -> CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    /// 끌어서 고른 영역. 화면 밖은 자른다.
    public static func selection(from start: CGPoint, to end: CGPoint, in bounds: CGRect) -> CGRect? {
        let rect = rect(from: start, to: end).intersection(bounds)
        guard !rect.isNull, rect.width >= minimumSide, rect.height >= minimumSide else { return nil }
        return rect.integral.intersection(bounds)
    }

    /// 꼭짓점 · 변을 잡았다고 보는 거리.
    static let cornerReach: CGFloat = 10
    /// 도구를 쓰는 중 영역 안쪽에서는 보이는 손잡이만 잡는다. 넓게 잡으면 꼭짓점 · 변 가까이에 그리려다 영역이 바뀐다.
    static let handleReach: CGFloat = 5
    /// 그려 둔 사각형의 손잡이를 잡는 거리.
    static let boxReach: CGFloat = 7

    /// 사각형을 옮긴다. 화면 밖으로 내보내지 않는다.
    static func moved(_ rect: CGRect, by offset: CGSize, in bounds: CGRect) -> CGRect {
        CGRect(x: min(max(rect.minX + offset.width, bounds.minX), bounds.maxX - rect.width),
               y: min(max(rect.minY + offset.height, bounds.minY), bounds.maxY - rect.height), width: rect.width, height: rect.height)
    }

    /// 영역을 뺀 나머지 화면을 겹치지 않게 덮는 네 조각(위 · 아래 · 왼쪽 · 오른쪽). 영역이 없으면 첫 조각이 화면 전체다.
    static func outside(of selection: CGRect?, in bounds: CGRect) -> [CGRect] {
        guard let hole = selection else { return [bounds, .zero, .zero, .zero] }
        return [CGRect(x: bounds.minX, y: bounds.minY, width: bounds.width, height: hole.minY - bounds.minY),
                CGRect(x: bounds.minX, y: hole.maxY, width: bounds.width, height: bounds.maxY - hole.maxY),
                CGRect(x: bounds.minX, y: hole.minY, width: hole.minX - bounds.minX, height: hole.height),
                CGRect(x: hole.maxX, y: hole.minY, width: bounds.maxX - hole.maxX, height: hole.height)]
    }

    static func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    /// 크기를 바꾸는 손잡이 (#1552). 꼭짓점을 잡으면 두 축을, 변을 잡으면 그 축 하나만 움직이고 맞은편은 그대로다.
    struct ResizeGrip: Equatable {
        /// 움직이지 않는 맞은편 꼭짓점.
        let anchor: CGPoint
        /// 잡은 꼭짓점. 변을 잡았으면 그 변 위의 한쪽 끝이다.
        let grabbed: CGPoint
        let movesX: Bool
        let movesY: Bool

        /// 마우스가 point 에 있을 때 anchor 와 마주 보는 꼭짓점. 움직이지 않는 축은 잡은 자리 그대로다.
        func end(at point: CGPoint) -> CGPoint {
            CGPoint(x: movesX ? point.x : grabbed.x, y: movesY ? point.y : grabbed.y)
        }
    }

    /// 그 자리에서 잡히는 손잡이. 꼭짓점이 먼저이고(작은 영역에서는 가장 가까운 꼭짓점), 아니면 변 위 어디든 가장 가까운 변이다.
    static func resizeGrip(of rect: CGRect, at point: CGPoint, reach: CGFloat = cornerReach) -> ResizeGrip? {
        if let corner = corners(of: rect).min(by: { distance($0, point) < distance($1, point) }),
           abs(corner.x - point.x) <= reach, abs(corner.y - point.y) <= reach {
            let anchor = CGPoint(x: corner.x == rect.minX ? rect.maxX : rect.minX, y: corner.y == rect.minY ? rect.maxY : rect.minY)
            return ResizeGrip(anchor: anchor, grabbed: corner, movesX: true, movesY: true)
        }
        var nearest: (gap: CGFloat, grip: ResizeGrip)?
        func consider(_ gap: CGFloat, _ grip: ResizeGrip) {
            if gap <= reach, gap < nearest?.gap ?? .infinity { nearest = (gap, grip) }
        }
        if (rect.minX...rect.maxX).contains(point.x) {
            for y in [rect.minY, rect.maxY] {
                let anchor = CGPoint(x: rect.minX, y: y == rect.minY ? rect.maxY : rect.minY)
                consider(abs(point.y - y), ResizeGrip(anchor: anchor, grabbed: CGPoint(x: rect.maxX, y: y), movesX: false, movesY: true))
            }
        }
        if (rect.minY...rect.maxY).contains(point.y) {
            for x in [rect.minX, rect.maxX] {
                let anchor = CGPoint(x: x == rect.minX ? rect.maxX : rect.minX, y: rect.minY)
                consider(abs(point.x - x), ResizeGrip(anchor: anchor, grabbed: CGPoint(x: x, y: rect.maxY), movesX: true, movesY: false))
            }
        }
        return nearest?.grip
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    /// 고른 영역이 화면 이미지에서 차지하는 픽셀.
    public static func pixels(of selection: CGRect, scale: CGFloat) -> CGRect {
        CGRect(x: selection.minX * scale, y: selection.minY * scale, width: selection.width * scale, height: selection.height * scale).integral
    }

    /// 도구 막대 자리: 영역의 오른쪽 끝에 맞춰 영역 아래에 붙인다. 끌기를 마친 마우스에서 가깝다. 자리가 없으면 위, 둘 다 없으면 영역 안쪽 아래.
    /// 왼쪽으로 넘치면 화면 안으로 당긴다.
    public static func toolbarOrigin(for selection: CGRect, size: CGSize, in bounds: CGRect) -> CGPoint {
        let x = max(bounds.minX, min(selection.maxX, bounds.maxX) - size.width)
        if selection.maxY + size.height <= bounds.maxY { return CGPoint(x: x, y: selection.maxY) }
        if selection.minY - size.height >= bounds.minY { return CGPoint(x: x, y: selection.minY - size.height) }
        return CGPoint(x: x, y: selection.maxY - size.height)
    }

    static func arrowWings(from: CGPoint, to: CGPoint, length: CGFloat) -> [CGPoint] {
        let angle = atan2(to.y - from.y, to.x - from.x)
        return [angle + .pi * 5 / 6, angle - .pi * 5 / 6].map { CGPoint(x: to.x + cos($0) * length, y: to.y + sin($0) * length) }
    }
}
