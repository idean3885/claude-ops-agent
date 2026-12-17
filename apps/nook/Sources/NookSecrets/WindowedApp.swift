import AppKit

/// 관리 · 조회 · 편집 윈도우가 열려 있는 동안만 일반 앱이 된다 (#1488). Dock 에 아이콘이 나오고 ⌘Tab 으로 돌아올 수 있다. 모두 닫으면 상단 바에만 남는다.
/// 상단 바 앱(accessory)으로 윈도우를 띄우면, 지문 확인 프로그램이 닫힐 때 macOS 가 다음에 앞에 올 앱에서 이 앱을 빼고
/// 그 전 앱을 앞으로 가져와 윈도우가 뒤로 밀린다. 일반 앱은 그대로 앞에 남는다(실측 2026-12-17, macOS 26.5.1).
final class WindowedApp {
    private var observers: [NSObjectProtocol] = []
    /// 열려 있는 윈도우. 보이는지로 판단하지 않는다: 「입력」으로 앱을 숨긴 동안(NSApp.hide)에도 열린 것이고, 숨긴 채 닫힐 수도 있다.
    private var open: Set<ObjectIdentifier> = []

    init() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] notification in
                guard let self, let window = notification.object as? NSWindow, Self.counts(window) else { return }
                self.open.insert(ObjectIdentifier(window))
                if NSApp.activationPolicy() != .regular { self.becomeRegular(showing: window) }
            },
            center.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { [weak self] notification in
                guard let self, let window = notification.object as? NSWindow, self.open.remove(ObjectIdentifier(window)) != nil else { return }
                // 조회 화면을 닫고 편집 화면을 여는 것처럼 이어지는 윈도우가 있을 수 있어 다음 차례에 본다.
                DispatchQueue.main.async { if self.open.isEmpty { NSApp.setActivationPolicy(.accessory) } }
            },
        ]
    }

    /// macOS 는 앱이 앞으로 나오는 순간의 종류를 기억한다. 이미 앞인 채로 종류만 바꾸면 지문 확인 뒤에 여전히 밀리고,
    /// 다시 활성화해도 앞인 채라 달라지지 않는다. 윈도우가 없는 Dock 에 초점을 잠깐 넘겼다가 돌아온다(순서별로 실측 2026-12-17).
    private func becomeRegular(showing window: NSWindow) {
        NSApp.setActivationPolicy(.regular)
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first?.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self, weak window] in
            guard let self, let window, self.open.contains(ObjectIdentifier(window)) else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    /// 팝오버 · 파일 선택(패널)과 윈도우 안의 시트는 세지 않는다.
    private static func counts(_ window: NSWindow) -> Bool {
        window.styleMask.contains(.titled) && !(window is NSPanel) && !window.isSheet
    }
}
