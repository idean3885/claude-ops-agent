import CoreGraphics

/// 앱 아이콘 토큰 (#1552). Nook 안의 앱 아이콘은 모두 같은 틀이고, 앱마다 다른 것은 그림(AppGlyph) 하나뿐이다.
/// 바탕 타일 · 색 · 그림 자리(가운데) · 그림 크기 · 선 굵기 · Nook 배지는 여기 값을 모든 앱이 같이 쓴다.
/// 탭의 작은 기호도 같은 그림을 그려, 앱 아이콘과 모양 · 방향이 갈리지 않는다.
/// 좌표는 한 변이 1 인 정사각형이고 원점은 왼쪽 아래다.
public enum AppIconStyle {
    /// 앱 아이콘의 바탕 그라데이션(위 → 아래). 모든 앱이 같은 색이고, 블로그 사이드바(민트 → 라벤더 → 피치)를 조금 진하게 쓴다.
    public static let colors: [UInt32] = [0xCFE8DF, 0xDADAF0, 0xF1DFD0]
    /// 그림의 선 색 · 점 색(블로그 제목 · 본문 색). Nook 배지는 이 값을 쓰지 않고 Nook 색을 그대로 쓴다.
    public static let lineColor: UInt32 = 0x141414
    public static let dotColor: UInt32 = 0x777777
    /// macOS 아이콘 격자: 1024 안에 824 크기의 둥근 사각형.
    public static let tile = CGRect(x: 100.0 / 1024, y: 100.0 / 1024, width: 824.0 / 1024, height: 824.0 / 1024)
    /// 그림이 들어가는 정사각형의 한 변(타일에 대한 비율). 그림은 경계 상자를 이 정사각형의 가운데에 맞춘다.
    public static let glyphSide: CGFloat = 0.56
    /// 그림의 선 굵기(그림 정사각형에 대한 비율).
    public static let lineWidth: CGFloat = 0.085
}

/// 앱마다 다른 그림: 선(stroke)과 점(fill). 좌표는 한 변이 1 인 정사각형이다.
public struct AppGlyph {
    public let line: CGPath
    public let dot: CGPath

    public static func of(_ module: Module) -> AppGlyph? {
        switch module.id {
        case Module.secrets.id: return AppGlyph(line: NookMark.key(), dot: NookMark.keyDot())
        case Module.capture.id: return AppGlyph(line: NookMark.captureCorners(), dot: NookMark.captureDot())
        default: return nil
        }
    }

    /// 선 굵기까지 넣은 경계 상자의 가운데를 한 변이 1 인 정사각형의 가운데(0.5, 0.5)에 맞추고, 긴 변이 1 이 되게 늘인 그림.
    /// 그림마다 좌표를 어디에 두었든 같은 자리 · 같은 크기로 보인다.
    public func centered(lineWidth: CGFloat = AppIconStyle.lineWidth) -> AppGlyph {
        let bounds = line.boundingBoxOfPath.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2).union(dot.boundingBoxOfPath)
        let scale = 1 / max(bounds.width, bounds.height)
        var transform = CGAffineTransform(translationX: 0.5, y: 0.5)
            .scaledBy(x: scale, y: scale)
            .translatedBy(x: -bounds.midX, y: -bounds.midY)
        return AppGlyph(line: line.copy(using: &transform) ?? line, dot: dot.copy(using: &transform) ?? dot)
    }
}
