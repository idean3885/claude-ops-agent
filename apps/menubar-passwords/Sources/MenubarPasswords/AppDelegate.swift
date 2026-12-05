import AppKit
import ApplicationServices
import PasswordsCore
import PasswordsKeychain

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let store: CredentialStore = KeychainCredentialStore()
    private var statusItem: NSStatusItem?
    private let deleteMenu = NSMenu(title: "항목 삭제")
    private var registerWindow: RegisterWindowController?
    private var picker: PickerController?
    private let hotKey = GlobalHotKey()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: "암호")
        item.menu = buildMenu()
        statusItem = item

        picker = PickerController(store: store)
        let status = hotKey.register { [weak self] in self?.picker?.open() }
        AppLog.result("hotkey-register", host: nil, code: LogCode(status: status))
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(withTitle: "항목 등록…", action: #selector(openRegister), keyEquivalent: "").target = self
        let deleteItem = NSMenuItem(title: "항목 삭제", action: nil, keyEquivalent: "")
        deleteMenu.delegate = self
        deleteItem.submenu = deleteMenu
        menu.addItem(deleteItem)
        menu.addItem(withTitle: "손쉬운 사용 권한 확인", action: #selector(checkAccessibility), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === deleteMenu else { return }
        menu.removeAllItems()
        let hosts: [HostName]
        do {
            hosts = try store.list()
        } catch {
            AppLog.result("list", host: nil, code: LogCode(error: error))
            menu.addItem(withTitle: "목록을 읽지 못했습니다", action: nil, keyEquivalent: "")
            return
        }
        if hosts.isEmpty {
            menu.addItem(withTitle: "등록된 항목 없음", action: nil, keyEquivalent: "")
        }
        for host in hosts {
            let item = NSMenuItem(title: host.value, action: #selector(deleteHost(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = host.value
            menu.addItem(item)
        }
    }

    @objc private func openRegister() {
        if registerWindow == nil { registerWindow = RegisterWindowController(store: store) }
        NSApp.activate(ignoringOtherApps: true)
        registerWindow?.showWindow(nil)
        registerWindow?.window?.makeKeyAndOrderFront(nil)
    }

    @objc private func deleteHost(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let host = try? HostName(normalizing: raw) else { return }
        do {
            try store.delete(host: host)
            AppLog.result("delete", host: host, code: "ok")
        } catch {
            AppLog.result("delete", host: host, code: LogCode(error: error))
        }
    }

    @objc private func checkAccessibility() {
        let trusted = Accessibility.isTrusted(prompt: true)
        let alert = NSAlert()
        alert.messageText = trusted ? "손쉬운 사용 권한이 있습니다." : "손쉬운 사용 권한이 없습니다."
        alert.informativeText = trusted
            ? "단축키로 고른 항목을 앞 앱에 타이핑할 수 있습니다."
            : "시스템 설정 > 개인정보 보호 및 보안 > 손쉬운 사용에서 MenubarPasswords 를 켜 주세요."
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

enum Accessibility {
    static func isTrusted(prompt: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }
}

