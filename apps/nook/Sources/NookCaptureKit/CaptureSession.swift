import AppKit
import ScreenCaptureKit

/// 멈춘 화면 한 장.
struct ScreenShot {
    let screen: NSScreen
    let image: CGImage
    let scale: CGFloat
}

/// 모든 화면을 지금 모습으로 멈춘다. 캡처 화면을 띄우기 전이라 열려 있던 메뉴도 그대로 담긴다.
/// 화면 목록은 대기 중에 받아 두고(prepare) 찍을 때는 모든 화면을 동시에 찍는다. 목록 조회와 순서대로 기다리는 시간이 누른 뒤 지연의 절반이었다 (#1488).
@available(macOS 14.0, *)
@MainActor
final class ScreenShooter {
    private var displays: [CGDirectDisplayID: SCDisplay] = [:]

    func prepare() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        displays = Dictionary(content.displays.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func shoot() async throws -> [ScreenShot] {
        let known = NSScreen.screens.allSatisfy { displays[$0.displayID] != nil }
        if !known { try await prepare() }
        do {
            return try await shootAll()
        } catch where known {
            // 받아 둔 목록이 낡았을 수 있다. 새로 받아 한 번만 다시 찍는다.
            try await prepare()
            return try await shootAll()
        }
    }

    private func shootAll() async throws -> [ScreenShot] {
        let screens = NSScreen.screens.filter { displays[$0.displayID] != nil }
        let tasks = screens.map { screen -> Task<CGImage, Error> in
            let filter = SCContentFilter(display: displays[screen.displayID]!, excludingWindows: [])
            let configuration = SCStreamConfiguration()
            configuration.width = Int(screen.frame.width * screen.backingScaleFactor)
            configuration.height = Int(screen.frame.height * screen.backingScaleFactor)
            configuration.showsCursor = false
            return Task { try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) }
        }
        var shots: [ScreenShot] = []
        for (screen, task) in zip(screens, tasks) {
            shots.append(ScreenShot(screen: screen, image: try await task.value, scale: screen.backingScaleFactor))
        }
        return shots
    }
}

private extension NSScreen {
    var displayID: CGDirectDisplayID {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0
    }
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// 캡처 한 번: 화면마다 선택 화면을 띄우고, 복사 · 저장 · 핀 · 취소 중 하나로 끝낸다.
final class CaptureSession {
    private var overlays: [(panel: NSPanel, view: CaptureView)] = []
    private let previousApp = NSWorkspace.shared.frontmostApplication
    private let onPin: (CaptureOutput, NSRect) -> Void
    private let onEnd: () -> Void

    init(shots: [ScreenShot], onPin: @escaping (CaptureOutput, NSRect) -> Void, onEnd: @escaping () -> Void) {
        self.onPin = onPin
        self.onEnd = onEnd
        for shot in shots { overlays.append(makeOverlay(shot)) }
        show()
    }

    private func makeOverlay(_ shot: ScreenShot) -> (panel: NSPanel, view: CaptureView) {
        let panel = OverlayPanel(contentRect: shot.screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.level = .screenSaver
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let background = NSView(frame: NSRect(origin: .zero, size: shot.screen.frame.size))
        background.wantsLayer = true
        background.layer?.contents = shot.image
        let view = CaptureView(frame: background.bounds)
        view.autoresizingMask = [.width, .height]
        background.addSubview(view)
        panel.contentView = background
        view.onSelectionStart = { [weak self, weak view] in
            self?.overlays.filter { $0.view !== view }.forEach { $0.view.clear() }
            view?.window?.makeKey()
        }
        view.onAction = { [weak self, weak view] action in
            guard let self, let view else { return }
            self.finish(action, shot: shot, view: view)
        }
        return (panel, view)
    }

    private func show() {
        for overlay in overlays {
            overlay.panel.orderFrontRegardless()
            overlay.panel.makeFirstResponder(overlay.view)
        }
        takeFocus(retries: 60)
    }

    /// 화면은 바로 보이고 마우스로 바로 고를 수 있다. 키 입력은 fn 을 뗀 뒤에 가져온다.
    /// 누른 채 가져오면 이 앱은 fn 을 떼는 것만 받아 이모지 창을 연다. 오래 누르고 있으면 1초 안팎 뒤 그냥 가져온다.
    private func takeFocus(retries: Int) {
        guard !overlays.isEmpty else { return }
        if retries > 0, CGEventSource.flagsState(.combinedSessionState).contains(.maskSecondaryFn) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.015) { [weak self] in self?.takeFocus(retries: retries - 1) }
            return
        }
        EmojiPalette.closeSoon()
        let current = claimKey()
        keepFocus(checks: 40)
        // 커서는 마우스를 움직여야 바뀐다. 가만히 둔 동안에도 고를 수 있음을 보이게 바로 바꾼다.
        if let view = current?.view, view.selection == nil { NSCursor.crosshair.set() }
    }

    /// 키 입력을 받을 화면: 선택한 영역이 있는 화면, 없으면 마우스가 있는 화면.
    @discardableResult
    private func claimKey() -> (panel: NSPanel, view: CaptureView)? {
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        let current = overlays.first { $0.view.selection != nil } ?? overlays.first { $0.panel.frame.contains(mouse) } ?? overlays.first
        current?.panel.makeKey()
        return current
    }

    /// 캡처 직전에 닫힌 화면이 있으면 macOS 가 그 전 앱을 다시 앞으로 가져와 초점을 잃는다. 화면은 보이는데 Esc 가 듣지 않는다.
    /// 시작하고 2초 동안 확인해 잃었으면 다시 가져온다. 저장할 자리를 묻는 동안에는 화면이 내려가 있어 멈춘다.
    private func keepFocus(checks: Int) {
        guard checks > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            guard let self, self.overlays.contains(where: { $0.panel.isVisible }) else { return }
            if !NSApp.isActive || !self.overlays.contains(where: { $0.panel.isKeyWindow }) { self.claimKey() }
            self.keepFocus(checks: checks - 1)
        }
    }

    private func finish(_ action: CaptureView.Action, shot: ScreenShot, view: CaptureView) {
        if action == .cancel {
            end()
            return
        }
        guard let selection = view.selection,
              let output = CaptureOutput(screen: shot.image, scale: shot.scale, selection: selection, markups: view.markups) else {
            NSSound.beep()
            return
        }
        switch action {
        case .copy:
            guard output.copy() else {
                NSSound.beep()
                return
            }
        case .save:
            overlays.forEach { $0.panel.orderOut(nil) }
            // 저장을 취소하면 고른 영역과 표시를 그대로 다시 보인다.
            guard output.save() else {
                show()
                return
            }
        case .pin:
            let frame = shot.screen.frame
            onPin(output, NSRect(x: frame.minX + selection.minX, y: frame.maxY - selection.maxY,
                                 width: selection.width, height: selection.height))
        case .cancel: break
        }
        end()
    }

    private func end() {
        EmojiPalette.closeIfOpen()
        overlays.forEach { $0.panel.orderOut(nil) }
        overlays = []
        previousApp?.activate(options: [])
        onEnd()
    }
}
