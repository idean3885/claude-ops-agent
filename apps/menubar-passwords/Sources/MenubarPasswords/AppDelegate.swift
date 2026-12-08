import AppKit
import ApplicationServices
import PasswordsCore
import PasswordsKeychain
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let keychainStore = KeychainCredentialStore()
    private var store: CredentialStore { keychainStore }
    /// 회전 중인 새 암호의 보류 칸. 같은 접근 목록 규칙의 키체인 항목을 다른 서비스 이름으로 둔다 (#1422).
    private let pendingStore = KeychainCredentialStore(service: KeychainCredentialStore.defaultService + ".pending")
    private var rotation: Rotation { Rotation(current: keychainStore, pending: pendingStore) }
    private var statusItem: NSStatusItem?
    private var panel: StatusPanel?
    private var outsideClickMonitor: Any?
    /// 키체인을 쓰는 팝오버 버튼 동작 동안 팝오버를 닫지 않는다 (#1424).
    private var panelHold = PanelHold()
    private let popoverModel = StatusPopoverModel()
    private let ruleSelection = RuleSelection()
    private var registerWindow: RegisterWindowController?
    private var picker: PickerController?
    private let hotKey = GlobalHotKey()
    /// 업데이트 버튼의 진행. 대조 중 · 실행 뒤에는 버튼을 다시 내지 않는다.
    private enum UpdateState { case idle, verifying, launched }
    private var updateState = UpdateState.idle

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

        // 다른 프로그램에 「항상 허용」 등으로 넓어진 항목은 시작할 때 이 앱 하나 · 암호 요구로 되돌린다 (ADR-0051).
        repairWidenedAccess()
        picker = PickerController(store: store)
        let status = hotKey.register { [weak self] in self?.picker?.open() }
        AppLog.result("hotkey-register", host: nil, code: LogCode(status: status))
    }

    /// 상단 바 아이콘 바로 아래에 붙는 패널을 만든다. NSPopover 는 이 맥(macOS 26)에서 상단 바와
    /// 떨어진 자리에 떠서, 위치를 직접 계산하는 테두리 없는 패널로 띄운다.
    private func configurePopover() {
        let actions = StatusPopoverActions(
            openRegister: { [weak self] in self?.openRegister(.new) },
            delete: { [weak self] host in self?.holdingPanel { self?.delete(host: host) } },
            rotate: { [weak self] host in self?.holdingPanel { self?.rotate(host: host) } },
            replace: { [weak self] host in self?.replace(host: host) },
            copyPending: { [weak self] host in self?.holdingPanel { self?.copyPending(host: host) } },
            confirm: { [weak self] host in self?.holdingPanel { self?.confirm(host: host) } },
            cancel: { [weak self] host in self?.holdingPanel { self?.cancel(host: host) } },
            openAccessibilitySettings: { [weak self] in self?.openAccessibilitySettings() },
            update: { [weak self] in self?.launchUpdate() },
            quit: { NSApp.terminate(nil) }
        )
        let panel = StatusPanel(rootView: StatusPopoverView(model: popoverModel, rules: ruleSelection, actions: actions))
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
        guard panelHold.allowsClose else { return }
        panel?.orderOut(nil)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// 키체인 암호 대화상자가 떠도 팝오버가 닫히지 않게 붙잡고 동작을 실행한다.
    /// 대화상자가 남긴 포커스 이동 · 바깥 클릭은 동작이 끝난 뒤 메인 큐에서 처리되므로, 다음 차례에 놓고 팝오버를 다시 앞으로 가져온다.
    private func holdingPanel(_ work: () -> Void) {
        panelHold.begin()
        work()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdReleaseDelay) { [weak self] in
            guard let self, self.panelHold.end(), let panel = self.panel, panel.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private static let holdReleaseDelay: TimeInterval = 0.3

    /// 팝오버를 열 때마다 목록 · 권한 상태 · 플러그인 설치본의 버전을 새로 읽는다. 등록 윈도우의 저장 · 삭제는 다음 열기에 보인다.
    private func refreshPopoverModel() {
        repairWidenedAccess()
        ruleSelection.reload()
        popoverModel.accessibilityTrusted = Accessibility.isTrusted(prompt: false)
        popoverModel.update = updateState == .idle ? AppUpdater.check() : nil
        do {
            popoverModel.hosts = .loaded(try store.list())
        } catch {
            AppLog.result("list", host: nil, code: LogCode(error: error))
            popoverModel.hosts = .unreadable
        }
        do {
            popoverModel.pending = Set(try rotation.pendingHosts())
        } catch {
            AppLog.result("pending-list", host: nil, code: LogCode(error: error))
            popoverModel.pending = []
        }
    }

    /// 접근 목록을 점검해 되돌린다. 다른 프로그램이 들어가 있던 항목만 팝오버에 경고하고, 암호 요구만 빠진 이전 버전 항목은 로그만 남긴다.
    /// 점검 실패 경고는 다음 점검이 성공하면 지운다. 되돌림 경고는 앱을 끌 때까지 남긴다.
    private func repairWidenedAccess() {
        do {
            var result = try keychainStore.repairWidenedAccess()
            let pendingResult = try pendingStore.repairWidenedAccess()
            result.widened += pendingResult.widened
            result.upgraded += pendingResult.upgraded
            for host in result.widened { AppLog.result("access-repair", host: host, code: "widened") }
            for host in result.upgraded { AppLog.result("access-repair", host: host, code: "upgraded") }
            if !result.widened.isEmpty {
                let names = result.widened.map(\.value).joined(separator: ", ")
                popoverModel.accessNotice = "다른 프로그램의 접근을 막고 되돌림: \(names)"
            } else if popoverModel.accessNotice == Self.repairFailedNotice {
                popoverModel.accessNotice = nil
            }
        } catch {
            AppLog.result("access-repair", host: nil, code: LogCode(error: error))
            popoverModel.accessNotice = Self.repairFailedNotice
        }
    }

    private static let repairFailedNotice = "접근 목록을 점검하지 못함"

    /// 저장하면 그 호스트의 회전 보류를 지운다. 교체도 같은 저장을 거쳐 보류가 비워진다 (#1422 · #1426).
    private func openRegister(_ form: RegisterForm) {
        closePanel()
        if registerWindow == nil {
            registerWindow = RegisterWindowController(store: store, rules: ruleSelection) { [weak self] host in self?.discardPending(host: host) }
        }
        ruleSelection.reload()
        NSApp.activate(ignoringOtherApps: true)
        registerWindow?.present(form)
    }

    /// 교체: 그 호스트 · 지금 아이디로 등록 화면을 연다. 아이디를 읽지 못해도 빈 아이디로 연다 (#1426).
    private func replace(host: HostName) {
        var username = ""
        do {
            username = try store.get(host: host)?.username ?? ""
        } catch {
            AppLog.result("replace-open", host: host, code: LogCode(error: error))
        }
        openRegister(.replacing(host: host, username: username))
    }

    private func delete(host: HostName) {
        do {
            try store.delete(host: host)
            try rotation.cancel(host: host)
            AppLog.result("delete", host: host, code: "ok")
        } catch {
            AppLog.result("delete", host: host, code: LogCode(error: error))
        }
        refreshPopoverModel()
    }

    /// 등록 화면에서 손으로 저장하면 그 항목의 보류는 낡은 값이다. 남겨 두면 확정할 때 방금 저장한 암호를 덮어쓴다 (#1422).
    private func discardPending(host: HostName) {
        do {
            try rotation.cancel(host: host)
        } catch {
            AppLog.result("rotate-discard", host: host, code: LogCode(error: error))
        }
    }

    /// 회전 시작: 새 암호를 보류에 두고 클립보드로 넘긴다. 지금 암호는 확정 전까지 그대로다 (#1422).
    private func rotate(host: HostName) {
        do {
            try SecretClipboard.startRotation(rotation, host: host, rule: ruleSelection.selected)
            AppLog.result("rotate-start", host: host, code: "ok")
            popoverModel.rotationNotice = "\(host.value): 새 암호를 복사함 (\(ruleSelection.selected.name) 규칙 · 60초 뒤 지움). 웹에서 바꾼 뒤 확정"
        } catch {
            AppLog.result("rotate-start", host: host, code: LogCode(error: error))
            popoverModel.rotationNotice = "\(host.value): 회전을 시작하지 못함"
        }
        refreshPopoverModel()
    }

    private func copyPending(host: HostName) {
        do {
            try SecretClipboard.copyPending(rotation, host: host)
            AppLog.result("rotate-copy", host: host, code: "ok")
            popoverModel.rotationNotice = "\(host.value): 새 암호를 다시 복사함 (60초 뒤 지움)"
        } catch {
            AppLog.result("rotate-copy", host: host, code: LogCode(error: error))
            popoverModel.rotationNotice = "\(host.value): 보류 암호를 읽지 못함"
        }
    }

    private func confirm(host: HostName) {
        do {
            try rotation.confirm(host: host)
            AppLog.result("rotate-confirm", host: host, code: "ok")
            popoverModel.rotationNotice = "\(host.value): 새 암호로 확정함"
        } catch {
            AppLog.result("rotate-confirm", host: host, code: LogCode(error: error))
            popoverModel.rotationNotice = "\(host.value): 확정하지 못함 (지금 암호 유지)"
        }
        refreshPopoverModel()
    }

    private func cancel(host: HostName) {
        do {
            try rotation.cancel(host: host)
            AppLog.result("rotate-cancel", host: host, code: "ok")
            popoverModel.rotationNotice = "\(host.value): 회전을 취소함 (지금 암호 유지)"
        } catch {
            AppLog.result("rotate-cancel", host: host, code: LogCode(error: error))
            popoverModel.rotationNotice = "\(host.value): 취소하지 못함"
        }
        refreshPopoverModel()
    }

    /// 출처를 릴리스와 대조한 뒤 맞을 때만 업데이트 명령을 터미널 창으로 연다. 결과는 버전 줄 자리에 보인다.
    /// 업데이트 명령이 이 앱을 종료하고 새 앱을 띄우므로, 띄운 뒤에는 다시 띄우지 않는다.
    private func launchUpdate() {
        guard updateState == .idle else { return }
        updateState = .verifying
        popoverModel.update = nil
        popoverModel.updateNotice = "릴리스와 출처를 대조하는 중"
        AppUpdater.verifyAndLaunch { [weak self] outcome, code in
            self?.finishUpdate(outcome)
            AppLog.result("update", host: nil, code: code)
        }
    }

    private func finishUpdate(_ outcome: AppUpdater.Outcome) {
        switch outcome {
        case .started(let date):
            updateState = .launched
            popoverModel.updateNotice = "업데이트 시작함 \(Self.clockFormatter.string(from: date)) · 결과는 터미널 창에 · 서명 확인 1회가 뜬다"
        case .sourceDiffers:
            updateState = .idle
            popoverModel.updateNotice = "출처가 릴리스와 달라 업데이트하지 않음"
        case .releaseUnverified:
            updateState = .idle
            popoverModel.updateNotice = "릴리스를 확인하지 못해 업데이트하지 않음"
        case .terminalUnavailable:
            updateState = .idle
            popoverModel.updateNotice = "터미널을 열지 못해 업데이트하지 않음"
        }
        popoverModel.update = updateState == .idle ? AppUpdater.check() : nil
    }

    private static let clockFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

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

