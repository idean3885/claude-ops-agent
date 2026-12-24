import AppKit
import NookModules
import SwiftUI

/// 윈도우 · 시트의 크기 조절 (#1576). 사람이 조절하기 전에는 내용에 맞춰 늘고 줄고, 조절한 뒤에는 그 크기를 기억해 그대로 연다.
/// 내용은 ResizableContent 에 넣는다. 윈도우가 내용보다 작으면 그 안에서 스크롤한다.
public final class WindowSizing: NSObject, NSWindowDelegate {
    enum Part { case content, footer }

    private weak var window: NSWindow?
    private var width: CGFloat
    private let minimum: CGSize
    private let memory: RememberedSize
    private var heights: [Part: CGFloat] = [:]
    private var scheduled = false
    private var resizeWatch: [NSObjectProtocol] = []
    /// 지금 바뀌는 크기가 여기서 맞춘 것인가. 사람이 정한 크기와 구분한다.
    private var fitting = false

    /// width 는 조절하기 전의 내용 폭, minimum 은 이보다 줄이면 버튼이 잘리는 내용 크기다.
    /// 윈도우에 delegate 가 있으면 그쪽의 windowWillResize 가 allowed(_:) 를 돌려줘야 최소 크기를 지킨다.
    public init(_ window: NSWindow, key: String, width: CGFloat, minimum: CGSize, defaults: UserDefaults = .standard) {
        self.window = window
        self.width = width
        self.minimum = minimum
        memory = RememberedSize(key: key, standard: .zero, defaults: defaults)
        super.init()
        window.styleMask.insert(.resizable)
        // 크기는 여기서만 정한다. 화면(NSHostingView)에 맡기면 줄을 더할 때 위아래로 함께 커진다 (#1472).
        (window.contentView as? NSHostingView<AnyView>)?.sizingOptions = []
        window.setContentSize(CGSize(width: width, height: minimum.height))
        if window.delegate == nil { window.delegate = self }
        // 끌어서 조절한 것은 끝날 때, 확대 버튼 · 화면 분할 · 윈도우 관리 앱이 바꾼 것은 바뀔 때 기억한다.
        resizeWatch = [
            NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: window, queue: nil) { [weak self] _ in
                self?.remember()
            },
            NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
                guard let self, !self.fitting, self.window?.inLiveResize == false else { return }
                self.remember()
            },
        ]
    }

    deinit { resizeWatch.forEach(NotificationCenter.default.removeObserver) }

    /// 보이기 직전에 부른다. 보인 뒤 맞추면 여는 순간 크기가 바뀌어 보인다 (#1474).
    public func prepare() {
        window?.contentView?.layoutSubtreeIfNeeded()
        fit()
    }

    /// 끌어서 조절할 때 허용하는 프레임 크기.
    public func allowed(_ frameSize: CGSize) -> CGSize {
        guard let window else { return frameSize }
        let chrome = window.glassChrome
        return CGSize(width: max(frameSize.width, minimum.width + chrome.width), height: max(frameSize.height, minimum.height + chrome.height))
    }

    public func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize { allowed(frameSize) }

    /// 화면이 스스로 정한 크기(열 보기처럼 폭이 바뀌는 화면). 조절한 뒤에는 쓰지 않는다.
    public func natural(_ size: CGSize) {
        width = size.width
        measured(.content, size.height)
    }

    func remember() {
        if let window { memory.remember(window.frame.size) }
    }

    /// 한 번의 갱신에서 중간 크기가 먼저 오면 윈도우가 잠깐 줄었다 돌아오며 흔들려, 마지막 크기만 쓴다 (#1474).
    func measured(_ part: Part, _ height: CGFloat) {
        heights[part] = height
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.scheduled = false
            self?.fit()
        }
    }

    private func fit() {
        // 끄는 동안 내용 높이가 바뀌어도 사람이 정하는 크기를 다시 고치지 않는다.
        guard let window, !window.inLiveResize else { return }
        fitting = true
        defer { fitting = false }
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame
        if let size = memory.remembered {
            window.setFrame(WindowFit.resized(window.frame, to: size, minimum: allowed(.zero), visible: visible), display: true)
        } else if let content = heights[.content], content > 0 {
            let size = CGSize(width: width, height: content + (heights[.footer] ?? 0))
            guard let frame = WindowFit.topAnchored(current: window.frame, chrome: window.glassChrome, content: size, visible: visible) else { return }
            window.setFrame(frame, display: true)
        }
    }
}

/// 크기를 조절하는 윈도우의 내용 (#1576). 내용은 스크롤하고, footer(저장 · 취소 같은 버튼 줄)는 윈도우를 줄여도 아래에 남는다.
public struct ResizableContent<Content: View, Footer: View>: View {
    private let sizing: () -> WindowSizing?
    private let content: Content
    private let footer: Footer

    /// 윈도우보다 화면을 먼저 만들어, sizing 은 크기를 잴 때 부른다.
    public init(_ sizing: @escaping () -> WindowSizing?, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer = { EmptyView() }) {
        self.sizing = sizing
        self.content = content()
        self.footer = footer()
    }

    public var body: some View {
        VStack(spacing: Space.none) {
            ScrollArea {
                content
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(Space.screen)
                    .measuredHeight { sizing()?.measured(.content, $0) }
            }
            if Footer.self != EmptyView.self {
                footer
                    .padding([.horizontal, .bottom], Space.screen)
                    .measuredHeight { sizing()?.measured(.footer, $0) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

private extension View {
    func measuredHeight(_ report: @escaping (CGFloat) -> Void) -> some View { HeightReport(report: report) { self } }
}

/// 내용의 높이를 레이아웃할 때 바로 알린다. onAppear 는 윈도우가 보인 뒤에 불려, 여는 순간 크기가 바뀌어 보인다.
private struct HeightReport: Layout {
    let report: (CGFloat) -> Void

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(proposal) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: proposal)
        report(bounds.height)
    }
}
