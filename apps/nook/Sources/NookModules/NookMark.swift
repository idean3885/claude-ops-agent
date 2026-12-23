import CoreGraphics

/// Nook 표식의 도형. 벽을 파낸 작은 자리(nook)를 겹친 아치 둘로 그린다 (#1488).
/// 앱 아이콘(NookIcon)과 상단 바 아이콘이 같은 도형을 쓴다. 외부 이미지 · 글꼴 글자 · SF Symbols 를 쓰지 않고 좌표로만 그린다.
/// 좌표는 한 변이 1 인 정사각형이고 원점은 왼쪽 아래다.
public enum NookMark {
    /// 바깥 아치(선으로 그린다)의 굵기.
    public static let lineWidth: CGFloat = 0.075

    public static func outerArch() -> CGPath {
        arch(centerX: 0.5, bottom: 0.14, halfWidth: 0.31, shoulder: 0.53)
    }

    public static func innerArch() -> CGPath {
        arch(centerX: 0.5, bottom: 0.14, halfWidth: 0.155, shoulder: 0.42)
    }

    /// Capture: 선택한 영역의 네 모서리(선)와 가운데 점(채움).
    public static func captureCorners() -> CGPath {
        let path = CGMutablePath()
        let low: CGFloat = 0.14, high: CGFloat = 0.86, arm: CGFloat = 0.2
        for (x, dx) in [(low, arm), (high, -arm)] {
            for (y, dy) in [(low, arm), (high, -arm)] {
                path.move(to: CGPoint(x: x + dx, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        return path
    }

    public static func captureDot() -> CGPath {
        CGPath(ellipseIn: CGRect(x: 0.38, y: 0.38, width: 0.24, height: 0.24), transform: nil)
    }

    /// Secrets: 열쇠(선)와 고리 안의 점(채움).
    public static func key() -> CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: CGRect(x: 0.12, y: 0.36, width: 0.36, height: 0.36))
        for (from, to) in [((0.48, 0.54), (0.9, 0.54)), ((0.86, 0.54), (0.86, 0.34)), ((0.69, 0.54), (0.69, 0.39))] {
            path.move(to: CGPoint(x: from.0, y: from.1))
            path.addLine(to: CGPoint(x: to.0, y: to.1))
        }
        return path
    }

    public static func keyDot() -> CGPath {
        CGPath(ellipseIn: CGRect(x: 0.24, y: 0.48, width: 0.12, height: 0.12), transform: nil)
    }

    /// Monitor: 오르내리는 값의 선과 지금 값의 점(채움).
    public static func pulse() -> CGPath {
        let path = CGMutablePath()
        path.addLines(between: [(0.06, 0.44), (0.24, 0.44), (0.38, 0.82), (0.56, 0.16), (0.68, 0.44), (0.78, 0.44)].map { CGPoint(x: $0.0, y: $0.1) })
        return path
    }

    public static func pulseDot() -> CGPath {
        CGPath(ellipseIn: CGRect(x: 0.8, y: 0.35, width: 0.18, height: 0.18), transform: nil)
    }

    private static func arch(centerX: CGFloat, bottom: CGFloat, halfWidth: CGFloat, shoulder: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: centerX - halfWidth, y: bottom))
        path.addLine(to: CGPoint(x: centerX - halfWidth, y: shoulder))
        path.addArc(center: CGPoint(x: centerX, y: shoulder), radius: halfWidth, startAngle: .pi, endAngle: 0, clockwise: true)
        path.addLine(to: CGPoint(x: centerX + halfWidth, y: bottom))
        path.closeSubpath()
        return path
    }
}
