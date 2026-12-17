import AppKit
import UniformTypeIdentifiers

/// 고른 영역의 결과 이미지와 내보내기. 이 모듈에서 클립보드를 쓰는 자리는 여기 하나이고 이미지만 쓴다(읽지 않는다).
public struct CaptureOutput {
    public let image: CGImage
    /// 화면에서 보이던 크기(포인트).
    public let size: CGSize

    /// 화면 이미지에서 영역을 자르고 표시를 얹는다. 픽셀은 줄이지 않는다.
    public init?(screen: CGImage, scale: CGFloat, selection: CGRect, markups: [Markup]) {
        let pixels = CaptureGeometry.pixels(of: selection, scale: scale)
        let source = screen.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
        guard let cropped = screen.cropping(to: pixels),
              let context = CGContext(data: nil, width: cropped.width, height: cropped.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: source ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(cropped, in: CGRect(x: 0, y: 0, width: cropped.width, height: cropped.height))
        context.translateBy(x: 0, y: CGFloat(cropped.height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -selection.minX, y: -selection.minY)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        markups.forEach { $0.draw() }
        NSGraphicsContext.restoreGraphicsState()
        guard let image = context.makeImage() else { return nil }
        self.image = image
        size = selection.size
    }

    public var png: Data? {
        let bitmap = NSBitmapImageRep(cgImage: image)
        bitmap.size = size   // 문서에 넣을 때 레티나 이미지가 두 배로 커지지 않게 한다.
        return bitmap.representation(using: .png, properties: [:])
    }

    @discardableResult
    func copy() -> Bool {
        guard let png else { return false }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        return pasteboard.setData(png, forType: .png)
    }

    /// 저장할 자리를 묻는다. 취소했거나 쓰지 못했으면 false 이고, 쓰지 못한 사유는 알린다.
    func save() -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.nameFieldStringValue = Self.fileName(at: Date())
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url, let png else { return false }
        do {
            try png.write(to: url, options: .atomic)
            return true
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
    }

    static func fileName(at date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return "화면 캡처 \(formatter.string(from: date)).png"
    }
}
