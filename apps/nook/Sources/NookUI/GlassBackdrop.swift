import AppKit
import NookDesign
import SwiftUI

/// 유리 바탕 (#1571): 뒤 화면을 흐리게 비추는 재질 위에 블로그 톤을 깐다. 윈도우와 팝오버의 바탕은 모두 이 부품이다.
/// 시스템 유리 효과(glassEffect)는 쓰지 않는다(GlassCard). 「투명도 줄이기」를 켜면 재질은 macOS 가 불투명하게 바꾼다.
public struct GlassBackdrop: View {
    public init() {}

    public var body: some View {
        BehindWindowBlur()
            .overlay(PanelTone())
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/// 재질 위에 까는 톤. 팝오버는 말풍선 모양으로 자르는 재질을 따로 가져 이것만 쓴다.
struct PanelTone: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        LinearGradient(colors: Palette.tone(scheme), startPoint: .topLeading, endPoint: .bottomTrailing)
            .opacity(ToneStyle.opacity)
    }
}

/// 윈도우 뒤를 비추는 재질. SwiftUI 재질은 윈도우 안쪽만 비춰 AppKit 것을 쓴다.
private struct BehindWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .underWindowBackground
        view.blendingMode = .behindWindow
        // 다른 앱으로 옮겨 가도 색이 회색으로 바뀌지 않게 한다. 암호 생성기처럼 브라우저 옆에 두고 쓰는 화면이 있다.
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

public extension NSWindow {
    /// 제목 있는 윈도우 · 시트의 내용을 유리 바탕 위에 둔다. 제목 막대까지 한 면으로 보인다.
    /// 화면을 돌려주어 부른 쪽이 크기 맞춤 방식을 정할 수 있다.
    @discardableResult
    func setGlassContent<Content: View>(_ view: Content) -> NSHostingView<AnyView> {
        styleMask.insert(.fullSizeContentView)
        titlebarAppearsTransparent = true
        isOpaque = false
        backgroundColor = .clear
        let host = NSHostingView(rootView: AnyView(view.background(GlassBackdrop())))
        contentView = host
        return host
    }

    /// 프레임에서 내용이 쓰지 못하는 크기(제목 막대). 유리 윈도우는 내용 영역이 제목 막대 아래까지라 contentRect 로는 잴 수 없다.
    var glassChrome: CGSize {
        CGSize(width: frame.width - contentLayoutRect.width, height: frame.height - contentLayoutRect.height)
    }
}
