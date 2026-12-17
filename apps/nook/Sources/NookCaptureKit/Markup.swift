import AppKit

/// 고른 영역 위에 그리는 표시 하나. 좌표는 화면 왼쪽 위가 원점인 포인트다.
public struct Markup: Equatable {
    public enum Shape: Equatable {
        case pen([CGPoint])
        /// 사각형. 채우면 가리기다: 불투명한 단색으로 덮어 결과 이미지에 아래 픽셀이 남지 않는다.
        /// 흐림 · 모자이크는 원래 글자를 짐작할 수 있어 쓰지 않는다.
        case box(CGRect, filled: Bool)
        case line(from: CGPoint, to: CGPoint)
        case arrow(from: CGPoint, to: CGPoint)
        case text(String, at: CGPoint)
    }

    public var shape: Shape
    public var color: MarkupColor

    public init(_ shape: Shape, color: MarkupColor = .red) {
        self.shape = shape
        self.color = color
    }

    /// 사각형이면 그 자리.
    var box: CGRect? {
        if case .box(let rect, _) = shape { return rect }
        return nil
    }

    var isFilled: Bool {
        if case .box(_, let filled) = shape { return filled }
        return false
    }
}

public enum MarkupTool: CaseIterable {
    case box, line, arrow, text, pen
}

/// 모두 불투명하다. 채운 사각형이 아래 내용을 가려야 하므로 반투명 색을 더하지 않는다.
public enum MarkupColor: Int, CaseIterable {
    case red, yellow, blue, black

    var value: NSColor {
        switch self {
        case .red: return NSColor(srgbRed: 0.93, green: 0.23, blue: 0.19, alpha: 1)
        case .yellow: return NSColor(srgbRed: 1.0, green: 0.80, blue: 0.0, alpha: 1)
        case .blue: return NSColor(srgbRed: 0.10, green: 0.45, blue: 0.91, alpha: 1)
        case .black: return NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        }
    }

    var name: String {
        switch self {
        case .red: return "빨강"
        case .yellow: return "노랑"
        case .blue: return "파랑"
        case .black: return "검정"
        }
    }
}

enum MarkupStyle {
    static let lineWidth: CGFloat = 3
    static let font = NSFont.systemFont(ofSize: 18, weight: .semibold)
    static let arrowHead: CGFloat = 14
}

extension Markup {
    /// 뒤집힌(왼쪽 위 원점) 지금 그래픽 컨텍스트에 그린다. 화면과 결과 이미지가 같은 코드를 쓴다.
    func draw() {
        color.value.set()
        switch shape {
        case .text(let string, let origin):
            (string as NSString).draw(at: origin, withAttributes: [.font: MarkupStyle.font, .foregroundColor: color.value])
        case .box(let rect, filled: false):
            stroke(NSBezierPath(rect: rect))
        case .box(let rect, filled: true):
            // 경계 픽셀이 반투명해지지 않게 정수 좌표로 넓힌다.
            NSBezierPath(rect: rect.integral).fill()
        case .pen(let points):
            guard let first = points.first else { return }
            let path = NSBezierPath()
            path.move(to: first)
            points.dropFirst().forEach { path.line(to: $0) }
            stroke(path)
        case .line(let from, let to):
            let path = NSBezierPath()
            path.move(to: from)
            path.line(to: to)
            stroke(path)
        case .arrow(let from, let to):
            let path = NSBezierPath()
            path.move(to: from)
            path.line(to: to)
            for wing in CaptureGeometry.arrowWings(from: from, to: to, length: MarkupStyle.arrowHead) {
                path.move(to: wing)
                path.line(to: to)
            }
            stroke(path)
        }
    }

    private func stroke(_ path: NSBezierPath) {
        path.lineWidth = MarkupStyle.lineWidth
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.stroke()
    }
}
