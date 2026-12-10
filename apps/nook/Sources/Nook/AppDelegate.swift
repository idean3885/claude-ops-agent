import AppKit
import ApplicationServices
import NookCore
import NookKeychain
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 마스터 키를 지문(보안 칩 키) · 복구 코드로 풀고 승인 윈도우 15분 동안만 메모리에 둔다 (ADR-0053, #1467).
    private let lock = VaultLock(store: SecureEnclaveKeyStore())
    /// 모든 항목과 (이전 회전이 남긴) 보류의 원천 (ADR-0053). 쓸 때마다 설정 파일의 백업 폴더로 복사한다. 설정이 없으면 기본 폴더로 켠다 (#1473).
    private lazy var vault = VaultFile(keySource: lock, backup: VaultBackup { NookSettings.load().backupFolder })
    /// 에이전트 승인 윈도우. 항목마다 15분이고 잠그면 모두 지운다 (#1468).
    private let agentApprovals = ItemApprovals()
    /// 원본이 아직 남은 파일 키 (#1479). 등록 화면이 저장할 때 적고, nook run 성공 뒤 원본을 지울지 물을 때 읽는다.
    private let remainingOriginals = RemainingOriginals()
    private var agentListener: AgentListener?
    private var vaultKeyWindow: VaultKeyWindowController?
    private var expiryTimer: Timer?
    private var statusItem: NSStatusItem?
    private var panel: StatusPanel?
    private var outsideClickMonitor: Any?
    /// 금고를 쓰는 팝오버 버튼 동작 동안 팝오버를 닫지 않는다 (#1424). 마스터 키를 풀 때 지문 확인 대화상자가 뜰 수 있다.
    private var panelHold = PanelHold()
    private let popoverModel = StatusPopoverModel()
    private let ruleSelection = RuleSelection()
    private var registerWindow: RegisterWindowController?
    private var importWindow: ImportWindowController?
    private var picker: PickerController?
    private let hotKey = GlobalHotKey()
    /// 업데이트 버튼의 진행. 대조 중 · 요청 뒤 결과가 나기 전에는 버튼을 다시 내지 않는다.
    private enum UpdateState { case idle, verifying, requested }
    private var updateState = UpdateState.idle
    /// 이 앱이 쓴 업데이트 요청의 이름(요청 시각). 상태 파일이 아직 이전 요청을 가리키면 작업이 시작되기 전이다.
    private var pendingUpdateRequest: String?
    private let updateWatch = UpdateWatch()
    private var updateTimer: Timer?
    private static let updatePollInterval: TimeInterval = 2
    /// 에이전트 실행 알림과 업데이트 결과 알림이 같이 쓴다.
    private let notifier = SystemNotifier()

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

        picker = PickerController(vault: vault)
        let status = hotKey.register { [weak self] in self?.picker?.open() }
        AppLog.result("hotkey-register", host: nil, code: LogCode(status: status))

        watchLock()
        startAgentListener()
        pollUpdate()
        if vault.exists {
            enableDefaultBackup()
        } else {
            openVaultKey()
        }
    }

    /// 금고를 만들거나 연 뒤 백업 폴더 설정이 없으면 기본 폴더로 정하고 바로 복사한다 (#1473). 이미 설치된 사용자도 다음 실행에 켜진다.
    private func enableDefaultBackup() {
        do {
            guard let outcome = try NookSettings.enableDefaultBackup(for: vault) else { return }
            AppLog.result("backup-folder", host: nil, code: "default")
            logBackup(outcome)
        } catch {
            AppLog.result("backup-folder", host: nil, code: LogCode(error: error))
        }
    }

    private func logBackup(_ outcome: VaultBackup.Outcome?) {
        if case .failed(let code) = outcome {
            AppLog.result("backup", host: nil, code: LogCode(error: VaultFile.Failure.writeFailed(code)))
        } else {
            AppLog.result("backup", host: nil, code: "ok")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        lockVault()
    }

    /// 금고와 에이전트 승인을 함께 잠근다. 잠근 뒤 에이전트 요청은 다시 지문을 묻는다.
    private func lockVault() {
        lock.lock()
        agentApprovals.revokeAll()
    }

    /// nook 명령의 XPC 요청을 받는다. 자식 프로세스는 ChildProcessRunner 만 띄운다.
    /// 시작할 때 지난 실행(비정상 종료)이 남긴 파일 키 임시 파일을 지운다. 리스너를 열기 전이라 실행 중인 명령이 없다 (#1479).
    private func startAgentListener() {
        let keyFiles = RunKeyFiles()
        keyFiles.removeLeftovers()
        let service = AgentService(vault: LockedVault(vault: vault, lock: lock), approvals: agentApprovals,
                                   runner: ChildProcessRunner(),
                                   events: AgentActivity(model: popoverModel, notifier: notifier,
                                                         originalPrompt: OriginalKeyPrompt(originals: remainingOriginals)),
                                   keyFiles: keyFiles, originals: remainingOriginals)
        let listener = AgentListener(service: service)
        switch listener.start() {
        case .listening:
            agentListener = listener
            popoverModel.agentListening = true
            AppLog.result("agent-listen", host: nil, code: "ok")
        case .unsigned:
            popoverModel.agentListening = false
            AppLog.result("agent-listen", host: nil, code: "unsigned")
        }
    }

    /// 메모리의 마스터 키를 지우는 자리: 15분 만료(주기 점검) · 화면 잠금 · 종료. 보안 칩 키가 무효면 복구 코드 화면을 연다.
    private func watchLock() {
        lock.onNeedsRecovery = { [weak self] in
            DispatchQueue.main.async { self?.openVaultKey() }
        }
        expiryTimer = Timer.scheduledTimer(withTimeInterval: Self.expiryCheckInterval, repeats: true) { [weak self] _ in
            self?.lock.expireIfDue()
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.lockVault()
            AppLog.result("lock", host: nil, code: "screen-locked")
        }
    }

    private static let expiryCheckInterval: TimeInterval = 15

    private func openVaultKey() {
        closePanel()
        if vaultKeyWindow == nil {
            let window = VaultKeyWindowController(vault: vault, lock: lock)
            window.onFinish = { [weak self] in
                self?.enableDefaultBackup()
                self?.refreshPopoverModel()
            }
            vaultKeyWindow = window
        }
        vaultKeyWindow?.present()
    }

    /// 팝오버의 「지문으로 열기」. 지문 확인 대화상자가 떠도 팝오버를 붙잡는다.
    private func unlock() {
        holdingPanel {
            do {
                _ = try vault.load()
                AppLog.result("unlock", host: nil, code: "ok")
            } catch {
                AppLog.result("unlock", host: nil, code: LogCode(error: error))
            }
        }
        refreshPopoverModel()
    }

    private func lockNow() {
        lockVault()
        AppLog.result("lock", host: nil, code: "ok")
        refreshPopoverModel()
    }

    /// 백업 폴더를 다른 폴더로 바꾸고 설정 파일에 둔 뒤 지금 금고를 바로 복사한다. 이전 폴더의 사본은 지우지 않는다.
    private func chooseBackupFolder() {
        closePanel()
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "백업 폴더로"
        panel.message = "금고 파일 사본을 둘 폴더를 고른다. 이 맥 밖(외장 디스크 · 동기화 폴더)이 좋다"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            try NookSettings(backupFolderPath: folder.path).save()
            AppLog.result("backup-folder", host: nil, code: "ok")
        } catch {
            AppLog.result("backup-folder", host: nil, code: LogCode(error: error))
            return
        }
        guard vault.exists else { return }
        do {
            logBackup(try vault.backUpNow())
        } catch {
            AppLog.result("backup", host: nil, code: LogCode(error: error))
        }
    }

    /// 상단 바 아이콘 바로 아래에 붙는 패널을 만든다. NSPopover 는 이 맥(macOS 26)에서 상단 바와
    /// 떨어진 자리에 떠서, 위치를 직접 계산하는 테두리 없는 패널로 띄운다.
    private func configurePopover() {
        let actions = StatusPopoverActions(
            openRegister: { [weak self] in self?.openRegister(.new) },
            openImport: { [weak self] in self?.openImport() },
            unlock: { [weak self] in self?.unlock() },
            lockNow: { [weak self] in self?.lockNow() },
            openVaultKey: { [weak self] in self?.openVaultKey() },
            chooseBackupFolder: { [weak self] in self?.chooseBackupFolder() },
            delete: { [weak self] item in self?.holdingPanel { self?.delete(item) } },
            replace: { [weak self] item in self?.replace(item) },
            openAccessibilitySettings: { [weak self] in self?.openAccessibilitySettings() },
            update: { [weak self] in self?.launchUpdate() },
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
        guard panelHold.allowsClose else { return }
        panel?.orderOut(nil)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
    }

    /// 지문 확인 대화상자가 떠도 팝오버가 닫히지 않게 붙잡고 동작을 실행한다.
    /// 대화상자가 남긴 포커스 이동 · 바깥 클릭은 동작이 끝난 뒤 메인 큐에서 처리되므로, 다음 차례에 놓고 팝오버를 다시 앞으로 가져온다.
    private func holdingPanel(_ work: () -> Void) {
        panelHold.begin()
        work()
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.holdReleaseDelay) { [weak self] in
            guard let self, self.panelHold.end(), let panel = self.panel, panel.isVisible else { return }
            panel.refit()
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        }
    }

    private static let holdReleaseDelay: TimeInterval = 0.3

    /// 팝오버를 열 때마다 목록 · 권한 상태 · 플러그인 설치본의 버전을 새로 읽는다. 등록 윈도우의 저장 · 삭제는 다음 열기에 보인다.
    private func refreshPopoverModel() {
        // 열린 채 내용이 바뀌면 SwiftUI 갱신이 끝난 다음 차례에 패널 크기를 다시 맞춘다 (#1483).
        defer { DispatchQueue.main.async { [weak self] in self?.panel?.refit() } }
        popoverModel.accessibilityTrusted = Accessibility.isTrusted(prompt: false)
        popoverModel.update = updateState == .idle ? AppUpdater.check() : nil
        popoverModel.backupFolder = NookSettings.load().backupFolderPath
        if case .failed = vault.lastBackup { popoverModel.backupFailed = true } else { popoverModel.backupFailed = false }
        popoverModel.vault = vaultStatus()
        // 팝오버를 여는 것만으로 지문을 묻지 않는다. 잠겨 있으면 목록 대신 「지문으로 열기」를 보인다.
        guard case .unlocked = popoverModel.vault else {
            popoverModel.items = vault.exists ? .locked : .loaded([])
            popoverModel.pending = []
            return
        }
        do {
            let contents = try vault.load()
            popoverModel.items = .loaded(contents.sortedItems.map(ItemSummary.init))
            popoverModel.pending = Rotation.pendingItemIDs(contents)
        } catch {
            AppLog.result("list", host: nil, code: LogCode(error: error))
            popoverModel.items = .unreadable
            popoverModel.pending = []
        }
    }

    private func vaultStatus() -> StatusPopoverModel.VaultStatus {
        guard vault.exists else { return .missing }
        switch lock.state {
        case .locked: return .locked
        case .needsRecovery: return .needsRecovery
        case .unlocked(let until): return .unlocked(until: until)
        }
    }

    private func openRegister(_ form: RegisterForm) {
        closePanel()
        if registerWindow == nil {
            registerWindow = RegisterWindowController(vault: vault, rules: ruleSelection, originals: remainingOriginals,
                                                      confirmFingerprint: { [vault, lock] reason in
                                                          try lock.confirm(try vault.readHeader(), reason: reason)
                                                      })
        }
        ruleSelection.reload()
        NSApp.activate(ignoringOtherApps: true)
        registerWindow?.present(form)
    }

    /// 키체인에서 가져오기 (#1469). 앱이 키체인을 직접 읽어 금고에 넣고, 원래 항목은 지우지 않는다.
    private func openImport() {
        closePanel()
        if importWindow == nil {
            let window = ImportWindowController(vault: vault)
            window.onFinish = { [weak self] in self?.refreshPopoverModel() }
            importWindow = window
        }
        importWindow?.present()
    }

    /// 수정: 그 항목으로 채운 등록 화면을 연다. 비밀 텍스트 키 값은 화면에 내지 않고, 비워 두면 저장 값이 남는다 (#1426, #1472). 읽지 못하면 열지 않는다.
    /// 이전 회전이 남긴 보류가 있으면 그 키 옆에 「넣기」로 보인다 (#1472).
    private func replace(_ summary: ItemSummary) {
        do {
            let contents = try vault.load()
            guard let item = contents.item(id: summary.id) else {
                AppLog.result("replace-open", host: nil, code: "not-found")
                return
            }
            openRegister(.replacing(item, pending: Rotation.pending(contents, itemID: item.id),
                                    originals: remainingOriginals.entries(itemID: item.id)))
        } catch {
            AppLog.result("replace-open", host: nil, code: LogCode(error: error))
        }
    }

    /// 항목을 지우면 그 항목의 보류도 함께 지운다. 「원본 남음」 기억도 지운다(그 항목으로는 더 실행하지 않는다).
    private func delete(_ summary: ItemSummary) {
        do {
            try vault.update { $0.delete(id: summary.id) }
            AppLog.result("delete", host: nil, code: "ok")
            do {
                try remainingOriginals.forget(itemID: summary.id)
            } catch {
                AppLog.result("file-key-original-forget", host: nil, code: LogCode(error: error))
            }
        } catch {
            AppLog.result("delete", host: nil, code: LogCode(error: error))
        }
        refreshPopoverModel()
    }

    /// 출처를 릴리스와 대조한 뒤 맞을 때만 업데이트 작업을 깨운다 (#1470). 결과는 버전 줄 자리에 보인다.
    /// 앱은 설치 명령을 띄우지 않는다. launchd 가 띄운 작업이 설치 명령을 실행하고 이 앱을 새 앱으로 바꾼다.
    private func launchUpdate() {
        guard updateState == .idle else { return }
        updateState = .verifying
        popoverModel.update = nil
        popoverModel.updateNotice = "릴리스와 출처를 대조하는 중"
        AppUpdater.verifyAndRequest { [weak self] outcome, code in
            self?.finishUpdate(outcome)
            AppLog.result("update", host: nil, code: code)
        }
    }

    private func finishUpdate(_ outcome: AppUpdater.Outcome) {
        switch outcome {
        case .started(let request):
            updateState = .requested
            pendingUpdateRequest = request.id
            popoverModel.updateNotice = "업데이트 요청함 \(Self.clockFormatter.string(from: request.requestedAt)) · 서명 확인 1회가 뜬다"
            startUpdateTimer()
        case .sourceDiffers:
            updateState = .idle
            popoverModel.updateNotice = "출처가 릴리스와 달라 업데이트하지 않음"
        case .releaseUnverified:
            updateState = .idle
            popoverModel.updateNotice = "릴리스를 확인하지 못해 업데이트하지 않음"
        case .requestFailed:
            updateState = .idle
            popoverModel.updateNotice = "업데이트 요청을 쓰지 못해 업데이트하지 않음"
        }
        popoverModel.update = updateState == .idle ? AppUpdater.check() : nil
    }

    /// 업데이트 작업이 쓰는 상태 파일을 읽는다. 진행 중이면 팝오버에 보이고, 끝난 결과는 한 번만 시스템 알림으로 보인다.
    /// 시작할 때 한 번 읽고, 요청했거나 진행 중인 동안만 주기적으로 읽는다. 성공하면 설치 명령이 이 앱을 내리고 새 앱이 이어서 읽는다.
    private func pollUpdate() {
        let (progress, toNotify) = updateWatch.poll()
        switch progress {
        case .none:
            break
        case .running:
            updateState = .requested
            popoverModel.updateNotice = "업데이트 중 · 서명 확인 1회가 뜬다"
            popoverModel.update = nil
            startUpdateTimer()
        case .finished(let status):
            if let pending = pendingUpdateRequest, status.request != pending { break }
            if updateState == .requested {
                updateState = .idle
                pendingUpdateRequest = nil
                stopUpdateTimer()
                popoverModel.update = AppUpdater.check()
            }
            if let result = toNotify { announce(result) }
        }
    }

    private func announce(_ status: UpdateStatus) {
        let log = (status.log as NSString).abbreviatingWithTildeInPath
        let title: String
        let body: String
        switch status.state {
        case .succeeded:
            title = "Nook 업데이트를 마침"
            body = "버전 \(status.version ?? AppUpdater.installedVersion ?? "-")"
        case .failed, .running:
            title = "Nook 업데이트 실패"
            let code = status.exitCode.map { " · 종료 \($0)" } ?? ""
            body = "\(status.reason ?? "-")\(code) · 로그 \(log)"
        }
        popoverModel.updateNotice = status.state == .succeeded ? "업데이트를 마침 · \(body)" : "업데이트 실패 · 로그 \(log)"
        notifier.post(title: title, body: body)
        AppLog.result("update-result", host: nil, code: status.state == .succeeded ? "succeeded" : "failed")
    }

    private func startUpdateTimer() {
        guard updateTimer == nil else { return }
        updateTimer = Timer.scheduledTimer(withTimeInterval: Self.updatePollInterval, repeats: true) { [weak self] _ in
            self?.pollUpdate()
        }
    }

    private func stopUpdateTimer() {
        updateTimer?.invalidate()
        updateTimer = nil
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

