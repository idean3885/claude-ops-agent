import AppKit
import NookDesign
import NookModules
import SwiftUI

/// 상단 바 아이콘에 붙는 말풍선 패널 (#1396). 위쪽 꼬리가 아이콘 가운데를 가리키고 꼬리 끝이 상단 바 바로 아래에 닿는다.
/// 배경은 시스템 반투명 재질 위에 윈도우와 같은 톤(ToneStyle)을 깐 것이고, 말풍선 모양은 재질 뷰의 마스크로 자른다.
public final class StatusPanel: NSPanel {
    private let hostingView: NSHostingView<AnyView>
    private let glass = NSVisualEffectView()
    private var arrowX: CGFloat = 0
    /// 마지막으로 띄운 아이콘 위치. 열린 채 내용이 바뀌면(지문으로 열기 · 잠그기 · 삭제) 이 자리에서 크기를 다시 맞춘다.
    private var anchor: NSRect?

    public init<Content: View>(rootView: Content) {
        hostingView = NSHostingView(rootView: AnyView(rootView))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
        isReleasedWhenClosed = false

        glass.material = .popover
        glass.blendingMode = .behindWindow
        glass.state = .active
        let tone = NSHostingView(rootView: PanelTone())
        tone.frame = glass.bounds
        tone.autoresizingMask = [.width, .height]
        glass.addSubview(tone)
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        glass.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: glass.topAnchor, constant: BubbleLayout.arrowHeight),
            hostingView.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
        ])
        contentView = glass
    }

    override public var canBecomeKey: Bool { true }

    /// Esc. 닫는 일은 팝오버를 띄운 쪽이 한다(바깥 클릭 감시 · 탭 상태를 함께 정리한다).
    public var onCancel: (() -> Void)?
    override public func cancelOperation(_ sender: Any?) { onCancel?() }

    /// 초점을 가져간 앱(화면 캡처)이 끝난 뒤 다시 키 입력을 받는다. 받지 못하면 Esc 로 닫히지 않는다.
    public func takeFocusBack() {
        guard isVisible else { return }
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
    }

    /// 이 목록(팝오버 목록)의 ⌘Z. 삭제 예정 복구만 여기 쌓인다 (#1485). 설정 윈도우는 따로 가진다.
    private let deletionUndo = UndoManager()
    override public var undoManager: UndoManager? { deletionUndo }

    /// 편집 메뉴의 「실행 취소」(⌘Z)가 이 윈도우에 닿게 한다.
    @objc func undo(_ sender: Any?) {
        deletionUndo.undo()
    }

    /// anchor(상단 바 아이콘의 화면 좌표) 바로 아래에 말풍선으로 띄운다.
    public func show(below anchor: NSRect) {
        self.anchor = anchor
        place(below: anchor)
        makeKeyAndOrderFront(nil)
    }

    /// 열려 있는 동안 내용 크기가 바뀌었으면 같은 자리에서 크기를 다시 맞춘다.
    /// 처음 연 크기에 고정되면, 잠긴 채 열고 지문으로 열었을 때 목록이 한 줄 높이로 눌려 보였다 (#1483).
    public func refit() {
        guard isVisible, let anchor else { return }
        place(below: anchor)
    }

    private func place(below anchor: NSRect) {
        hostingView.layoutSubtreeIfNeeded()
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchor.origin) }) ?? NSScreen.main
        let layout = BubbleLayout(anchor: anchor, content: hostingView.fittingSize, visible: screen?.visibleFrame ?? .zero)
        arrowX = layout.arrowX
        setFrame(layout.frame, display: false)
        glass.maskImage = bubbleMask(size: layout.frame.size)
        hasShadow = false
        hasShadow = true
    }

    /// 꼬리 달린 둥근 사각형 마스크. 이미지 좌표는 아래가 0 이라 꼬리는 위쪽(height) 에 있다.
    private func bubbleMask(size: NSSize) -> NSImage {
        let arrowX = self.arrowX
        return NSImage(size: size, flipped: false) { rect in
            let body = NSRect(x: 0, y: 0, width: rect.width, height: rect.height - BubbleLayout.arrowHeight)
            let path = NSBezierPath(roundedRect: body, xRadius: BubbleLayout.cornerRadius, yRadius: BubbleLayout.cornerRadius)
            let tail = NSBezierPath()
            tail.move(to: NSPoint(x: arrowX - BubbleLayout.arrowHalfWidth, y: body.maxY - 1))
            tail.curve(to: NSPoint(x: arrowX, y: rect.height),
                       controlPoint1: NSPoint(x: arrowX - BubbleLayout.arrowHalfWidth / 2, y: body.maxY),
                       controlPoint2: NSPoint(x: arrowX - 2, y: rect.height))
            tail.curve(to: NSPoint(x: arrowX + BubbleLayout.arrowHalfWidth, y: body.maxY - 1),
                       controlPoint1: NSPoint(x: arrowX + 2, y: rect.height),
                       controlPoint2: NSPoint(x: arrowX + BubbleLayout.arrowHalfWidth / 2, y: body.maxY))
            tail.close()
            NSColor.black.setFill()
            path.fill()
            tail.fill()
            return true
        }
    }
}
