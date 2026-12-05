import AppKit
import ApplicationServices
import PasswordsCore
import PasswordsKeychain
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store: CredentialStore = KeychainCredentialStore()
    private var statusItem: NSStatusItem?
    private var panel: StatusPanel?
    private var outsideClickMonitor: Any?
    private let popoverModel = StatusPopoverModel()
    private var registerWindow: RegisterWindowController?
    private var picker: PickerController?
    private let hotKey = GlobalHotKey()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: "암호")
        item.button?.target = self
        item.button?.action = #selector(togglePopover)
        statusItem = item
        configurePopover()

        // 손쉬운 사용 목록에는 앱이 한 번 요청해야 올라간다. 권한이 없으면 시작할 때 요청해
        // 목록에 올리고 macOS 의 안내 대화상자를 띄운다. 이미 켜져 있으면 아무것도 띄우지 않는다.
        _ = Accessibility.isTrusted(prompt: true)

        picker = PickerController(store: store)
        let status = hotKey.register { [weak self] in self?.picker?.open() }
        AppLog.result("hotkey-register", host: nil, code: LogCode(status: status))
    }

    /// 상단 바 아이콘 바로 아래에 붙는 패널을 만든다. NSPopover 는 이 맥(macOS 26)에서 상단 바와
    /// 떨어진 자리에 떠서, 위치를 직접 계산하는 테두리 없는 패널로 띄운다.
    private func configurePopover() {
        let actions = StatusPopoverActions(
            openRegister: { [weak self] in self?.openRegister() },
            delete: { [weak self] host in self?.delete(host: host) },
            openAccessibilitySettings: { [weak self] in self?.openAccessibilitySettings() },
            quit: { NSApp.terminate(nil) }
        )
        let panel = StatusPanel(rootView: StatusPopoverView(model: popoverModel, actions: actions))
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in self?.closePanel() }
        self.panel = panel
    }

    @objc private func togglePopover() {
        guard let panel else { return }
        if panel.isVisible {
            closePanel()
            return
        }
        guard let button = statusItem?.button, let buttonWindow = button.window else { return }
        refreshPopoverModel()
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        NSApp.activate(ignoringOtherApps: true)
        panel.show(below: anchor)
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.closePanel()
        }
    }

    private func closePanel() {
        panel?.orderOut(nil)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// 팝오버를 열 때마다 목록과 권한 상태를 새로 읽는다. 등록 윈도우의 저장 · 삭제는 다음 열기에 보인다.
    private func refreshPopoverModel() {
        popoverModel.accessibilityTrusted = Accessibility.isTrusted(prompt: false)
        do {
            popoverModel.hosts = .loaded(try store.list())
        } catch {
            AppLog.result("list", host: nil, code: LogCode(error: error))
            popoverModel.hosts = .unreadable
        }
    }

    private func openRegister() {
        closePanel()
        if registerWindow == nil { registerWindow = RegisterWindowController(store: store) }
        NSApp.activate(ignoringOtherApps: true)
        registerWindow?.showWindow(nil)
        registerWindow?.window?.makeKeyAndOrderFront(nil)
    }

    private func delete(host: HostName) {
        do {
            try store.delete(host: host)
            AppLog.result("delete", host: host, code: "ok")
        } catch {
            AppLog.result("delete", host: host, code: LogCode(error: error))
        }
        refreshPopoverModel()
    }

    private func openAccessibilitySettings() {
        closePanel()
        _ = Accessibility.isTrusted(prompt: true)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

enum Accessibility {
    static func isTrusted(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
}

