import AppKit
import SwiftUI

public extension View {
    /// 자리가 모자라 줄어든 한 줄 글자에 마우스를 올리면 그 자리에 전체를 보인다 (#1571). 줄어들지 않았으면 보이지 않는다.
    /// macOS 기본 도움말(.help)은 누를 수 있는 글자 위에서 뜨지 않았고(사용자 확인 2026-12-23), 떠도 1초 넘게 기다린다.
    func truncationTip(_ text: String, style: TextStyle) -> some View {
        modifier(TruncationTip(text: text, style: style))
    }
}

private struct TruncationTip: ViewModifier {
    let text: String
    let style: TextStyle
    @State private var fullWidth: CGFloat = 0

    func body(content: Content) -> some View {
        content
            // 줄지 않은 폭을 재는 보이지 않는 글자. 배경이라 자리를 차지하지 않는다.
            .background(Text(text).textStyle(style).lineLimit(1).fixedSize().background(GeometryReader { proxy in
                Color.clear.onAppear { fullWidth = proxy.size.width }.onChange(of: proxy.size.width) { fullWidth = $0 }
            }).hidden())
            .background(TipArea(text: text, style: style, fullWidth: fullWidth))
    }
}

private struct TipArea: NSViewRepresentable {
    let text: String
    let style: TextStyle
    let fullWidth: CGFloat

    func makeNSView(context: Context) -> TipAreaView { TipAreaView() }

    func updateNSView(_ view: TipAreaView, context: Context) {
        view.text = text
        view.style = style
        view.fullWidth = fullWidth
    }

    static func dismantleNSView(_ view: TipAreaView, coordinator: ()) { view.leave() }
}

/// 글자 뒤에 깔린 자리. 폭은 보이는 글자와 같다. 마우스는 macOS 추적 영역으로 봐, 위에 놓인 글자의 클릭 · 호버 처리와 겹치지 않는다.
final class TipAreaView: NSView {
    var text = ""
    var style = TextStyle.body
    var fullWidth: CGFloat = 0
    private var inside = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) {
        guard TruncationTipPanel.isTruncated(shown: bounds.width, full: fullWidth) else { return }
        inside = true
        TruncationTipPanel.shared.schedule(text, style: style, over: self)
    }

    override func mouseExited(with event: NSEvent) { leave() }

    /// 다른 줄이 띄운 것은 건드리지 않는다.
    func leave() {
        guard inside else { return }
        inside = false
        TruncationTipPanel.shared.hide()
    }

    /// 클릭은 위의 글자가 받는다.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 전체 글자를 보이는 작은 패널. 목록 · 카드 밖으로 넘칠 수 있어 따로 띄운다. 클릭은 아래 글자로 지나간다.
final class TruncationTipPanel: NSPanel {
    static let shared = TruncationTipPanel()
    private var scheduled: DispatchWorkItem?
    private var watch: Any?

    private init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        ignoresMouseEvents = true
        isReleasedWhenClosed = false
    }

    /// 반올림 차이로 줄지 않은 글자에 뜨지 않게 1pt 를 둔다.
    static func isTruncated(shown: CGFloat, full: CGFloat) -> Bool { shown > 0 && full > shown + 1 }

    /// 줄어든 글자의 왼쪽 끝에 맞춘 자리. 화면 오른쪽을 넘으면 그만큼 왼쪽으로 옮긴다.
    static func origin(over text: CGRect, size: CGSize, visible: CGRect) -> CGPoint {
        CGPoint(x: max(visible.minX, min(text.minX - Space.row, visible.maxX - size.width)), y: text.midY - size.height / 2)
    }

    func schedule(_ text: String, style: TextStyle, over view: NSView) {
        hide()
        let work = DispatchWorkItem { [weak self, weak view] in
            if let view { self?.show(text, style: style, over: view) }
        }
        scheduled = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Duration.tip, execute: work)
    }

    private func show(_ text: String, style: TextStyle, over view: NSView) {
        guard let window = view.window, window.isVisible else { return }
        let host = NSHostingView(rootView: TipLabel(text: text, style: style))
        contentView = host
        setContentSize(host.fittingSize)
        let area = window.convertToScreen(view.convert(view.bounds, to: nil))
        setFrameOrigin(Self.origin(over: area, size: frame.size, visible: (window.screen ?? NSScreen.main)?.visibleFrame ?? area))
        appearance = window.effectiveAppearance
        orderFront(nil)
        // 누르거나 스크롤하면 글자가 바뀌거나 움직인다. 마우스가 벗어난 것과 같이 치운다.
        watch = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
            self?.hide()
            return event
        }
    }

    func hide() {
        scheduled?.cancel()
        scheduled = nil
        if let watch { NSEvent.removeMonitor(watch) }
        watch = nil
        orderOut(nil)
    }
}

private struct TipLabel: View {
    let text: String
    let style: TextStyle

    var body: some View {
        Text(text)
            .textStyle(style)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, Space.row)
            .padding(.vertical, Space.tight)
            .background(Palette.toastFill, in: RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.iconButton, style: .continuous).strokeBorder(Palette.cardBorder, lineWidth: Palette.cardBorderWidth))
    }
}
