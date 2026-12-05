import AppKit
import SwiftUI

/// 상단 바 아이콘 아래에 붙는 테두리 없는 패널. 배경은 시스템 반투명 재질(팝오버 재질)이고 모서리는 둥글다.
final class StatusPanel: NSPanel {
    private let gapBelowMenuBar: CGFloat = 6
    private let cornerRadius: CGFloat = 14
    private let hostingView: NSHostingView<StatusPopoverView>

    init(rootView: StatusPopoverView) {
        hostingView = NSHostingView(rootView: rootView)
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        isReleasedWhenClosed = false

        let glass = NSVisualEffectView()
        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = cornerRadius
        glass.layer?.masksToBounds = true
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: glass.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        contentView = glass
    }

    override var canBecomeKey: Bool { true }

    /// anchor(상단 바 아이콘의 화면 좌표) 바로 아래, 가운데 정렬로 띄운다. 화면 밖으로 나가지 않게 좌우를 맞춘다.
    func show(below anchor: NSRect) {
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.origin) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var x = anchor.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        let y = anchor.minY - gapBelowMenuBar - size.height
        setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        makeKeyAndOrderFront(nil)
    }
}
