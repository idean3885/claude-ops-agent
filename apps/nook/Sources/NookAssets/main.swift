// 빌드 때 쓰는 파일을 만든다 (#1488). build.sh 가 부르고, 레포에는 만든 파일을 두지 않는다.
//   NookAssets icon <nook|모듈 id> <이름.iconset>  앱 아이콘. build.sh 가 iconutil 로 icns 를 만든다
//   NookAssets modules <파일.json>                모듈 목록. 설치 스크립트가 읽는다(원천은 NookModules/Module.swift)
import CoreGraphics
import Foundation
import ImageIO
import NookModules

func color(_ hex: UInt32) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

/// Nook 자체 표시(앱 아이콘 · 모듈 아이콘의 왼쪽 위 배지)의 색. 모듈 앱 그림의 색 토큰과 따로 간다(#1552).
let nookColors: [UInt32] = [0x3A4A7A, 0x1B2340]
/// 배지 바탕. Nook 아이콘보다 연하게 해 파스텔 바탕 위에서 대비를 낮춘다(#1552).
let badgeColors: [UInt32] = [0x7584B4, 0x56659A]
let nookLine = color(0xF4EFE6), nookDot = color(0xFFC36B)
let glyphLine = color(AppIconStyle.lineColor), glyphDot = color(AppIconStyle.dotColor)

/// Nook 안의 앱 아이콘은 AppIconStyle 토큰의 같은 틀에 앱마다 그림(AppGlyph)만 다르다 (#1552).
func art(_ module: String) -> AppGlyph? {
    Module.all.first { $0.id == module }.flatMap(AppGlyph.of)?.centered()
}

func fillTile(_ context: CGContext, _ rect: CGRect, _ colors: [UInt32]) {
    let radius = rect.width * 185 / 824
    context.saveGState()
    context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
    context.clip()
    // 색이 몇 개든 위에서 아래로 같은 간격으로 놓는다(#1552, 블로그 사이드바처럼 세 색도 쓴다).
    let locations = colors.indices.map { CGFloat($0) / CGFloat(max(colors.count - 1, 1)) }
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors.map(color) as CFArray, locations: locations)!
    context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
    context.restoreGState()
}

/// 한 변이 1 인 표식을 center 를 가운데로 side 크기로 그린다.
func drawMark(_ context: CGContext, line: CGPath, dot: CGPath, width: CGFloat, center: CGPoint, side: CGFloat,
              colors: (line: CGColor, dot: CGColor) = (nookLine, nookDot)) {
    context.saveGState()
    context.translateBy(x: center.x - side / 2, y: center.y - side / 2)
    context.scaleBy(x: side, y: side)
    context.setStrokeColor(colors.line)
    context.setLineWidth(width)
    context.setLineJoin(.round)
    context.setLineCap(.round)
    context.addPath(line)
    context.strokePath()
    context.setFillColor(colors.dot)
    context.addPath(dot)
    context.fillPath()
    context.restoreGState()
}

/// 이 픽셀보다 작으면 좌상단의 Nook 표시를 그리지 않는다. 알아볼 수 없고 그림만 가린다.
let smallestBadge = 48

func draw(_ module: AppGlyph?, pixels: Int) -> CGImage {
    let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.scaleBy(x: CGFloat(pixels), y: CGFloat(pixels))
    // macOS 아이콘 격자: 1024 안에 824 크기의 둥근 사각형.
    let tile = AppIconStyle.tile
    let center = CGPoint(x: tile.midX, y: tile.midY)
    guard let module else {
        fillTile(context, tile, nookColors)
        drawMark(context, line: NookMark.outerArch(), dot: NookMark.innerArch(), width: NookMark.lineWidth, center: center, side: tile.width * 0.72)
        return context.makeImage()!
    }
    fillTile(context, tile, AppIconStyle.colors)
    // 그림은 타일 가운데에 같은 크기로 둔다(경계 상자 기준).
    drawMark(context, line: module.line, dot: module.dot, width: AppIconStyle.lineWidth,
             center: center, side: tile.width * AppIconStyle.glyphSide, colors: (glyphLine, glyphDot))
    if pixels >= smallestBadge {
        // Nook 안의 앱이라는 표시. 알림 숫자(오른쪽 위) · 가상본 화살표(왼쪽 아래)와 겹치지 않는 왼쪽 위에 둔다.
        let badge = CGRect(x: 0.045, y: 0.625, width: 0.33, height: 0.33)
        context.setFillColor(nookLine)
        context.addPath(CGPath(roundedRect: badge.insetBy(dx: -0.014, dy: -0.014), cornerWidth: 0.085, cornerHeight: 0.085, transform: nil))
        context.fillPath()
        fillTile(context, badge, badgeColors)
        drawMark(context, line: NookMark.outerArch(), dot: NookMark.innerArch(), width: NookMark.lineWidth * 1.35,
                 center: CGPoint(x: badge.midX, y: badge.midY), side: badge.width * 0.8)
    }
    return context.makeImage()!
}

let arguments = CommandLine.arguments
if arguments.count == 3, arguments[1] == "modules" {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    try encoder.encode(Module.all).write(to: URL(fileURLWithPath: arguments[2]))
    exit(0)
}
guard arguments.count == 4, arguments[1] == "icon", (["nook"] + Module.all.map(\.id)).contains(arguments[2]) else {
    FileHandle.standardError.write(Data("NookAssets icon <nook|모듈 id> <이름.iconset> · NookAssets modules <파일.json>\n".utf8))
    exit(64)
}
let moduleArt = art(arguments[2])
guard arguments[2] == "nook" || moduleArt != nil else {
    FileHandle.standardError.write(Data("앱 아이콘 그림이 없다: \(arguments[2]). art(_:) 에 더한다.\n".utf8))
    exit(65)
}
let folder = URL(fileURLWithPath: arguments[3])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        let target = CGImageDestinationCreateWithURL(folder.appendingPathComponent(name) as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(target, draw(moduleArt, pixels: points * scale), nil)
        guard CGImageDestinationFinalize(target) else { exit(1) }
    }
}
