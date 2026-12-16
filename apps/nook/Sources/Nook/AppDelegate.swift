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
    /// 금고를 쓰는 팝오버 버튼 동작 동안 팝오버를 닫지 않는다 (#1424). 마스터 키를 풀 때 Touch ID 확인 대화상자가 뜰 수 있다.
    private var panelHold = PanelHold()
    private let popoverModel = StatusPopoverModel()
    /// 에이전트 상태(요청 받음 · 알림 권한 · 최근 실행 · 다시 확인할 어댑터). 팝오버와 설정이 함께 본다. 메모리에만 둔다.
    private let agentStatus = AgentStatusModel()
    private let ruleSelection = RuleSelection()
    private var registerWindow: RegisterWindowController?
    /// 참조 추가 열 보기 (#1507). 조회 화면의 「참조 추가…」가 연다.
    private var referenceWindow: ReferenceWindowController?
    private var purposeSheet: NSWindow?
    private var itemViewWindow: ItemViewWindowController?
    private var settingsWindow: SettingsWindowController?
    private var programSheet: NSWindow?
    private var importWindow: ImportWindowController?
    /// 단축키 입력 (#1507). 단축키 때 앞 앱을 기억하고 관리 윈도우의 「입력」으로 타이핑한다.
    private lazy var typing: TypingController = {
        let typing = TypingController(vault: vault, port: deliveryPort)
        typing.onRefused = { [weak self] decision in self?.tellNotTyped(decision) }
        typing.onTyped = { [weak self] in self?.closeAfterPurpose() }
        return typing
    }()
    private let hotKey = GlobalHotKey()
    /// ⌘Z 범위: 팝오버 목록 · 설정의 목록 각각에서 지운 삭제 예정 항목 (#1485).
    private enum ListPlace { case popover, settings }
    private var popoverDeletions = DeletionScope()
    private var settingsDeletions = DeletionScope()
    /// 10분 지난 삭제 예정 항목 정리: 앱 재시작 뒤 첫 잠금 해제 때와 열린 동안의 주기 점검 (#1485). 잠겨 있으면 Touch ID 를 묻지 않고 건너뛴다.
    private lazy var purger = DeletionPurger(isUnlocked: { [weak self] in self?.isUnlocked ?? false },
                                             purge: { [weak self] in self?.purgeExpired() })
    private let verifier = SystemExecutableVerifier()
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
    /// 파일 키를 실행 동안만 꺼내 두는 자리. 마지막 수단 run 과 SSH 어댑터가 함께 쓴다 (#1479, #1485).
    private let keyFiles = RunKeyFiles()
    /// 자격 증명 전달 포트 (ADR-0053 「컴포넌트 다이어그램」, #1485). 단축키 입력과 에이전트 요청이 이것만 거쳐 대상에 닿는다.
    /// 앱에 든 어댑터를 여기서 등록한다. 자식 프로세스는 ChildProcessRunner 만 띄운다.
    private lazy var deliveryPort: CredentialDeliveryPort = {
        let runner = ChildProcessRunner()
        return AdapterPort(adapters: [TypingAdapter(typer: AppKeyTyper()),
                                      SSHAdapter(runner: runner, keyFiles: keyFiles),
                                      APIAdapter(runner: runner)],
                           programAdapter: { ProgramAdapter(registration: $0, runner: runner) },
                           verifier: SystemExecutableVerifier())
    }()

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

        let status = hotKey.register { [weak self] in self?.openFromHotKey() }
        AppLog.result("hotkey-register", host: nil, code: LogCode(status: status))

        watchLock()
        startAgentListener()
        pollUpdate()
        // 시작할 때는 금고가 잠겨 있어 10분 지난 삭제 예정 항목을 정리하지 않는다(Touch ID 를 묻지 않는다). 첫 잠금 해제 때 한다.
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

    /// 금고와 에이전트 승인을 함께 잠근다. 잠근 뒤 에이전트 요청은 다시 Touch ID 를 묻는다.
    private func lockVault() {
        lock.lock()
        agentApprovals.revokeAll()
    }

    private var isUnlocked: Bool {
        if case .unlocked = lock.state { return true }
        return false
    }

    /// nook 명령의 XPC 요청을 받는다. 자식 프로세스는 ChildProcessRunner 만 띄운다.
    /// 시작할 때 지난 실행(비정상 종료)이 남긴 파일 키 임시 파일을 지운다. 리스너를 열기 전이라 실행 중인 명령이 없다 (#1479).
    private func startAgentListener() {
        keyFiles.removeLeftovers()
        // 이전 버전이 남긴 사용 기록 파일을 지운다. 최근 실행은 앱 메모리에만 둔다 (#1485).
        do {
            try PreviousUsageLog.remove()
        } catch {
            AppLog.result("usage-log-remove", host: nil, code: LogCode(error: error))
        }
        let service = AgentService(vault: LockedVault(vault: vault, lock: lock), approvals: agentApprovals,
                                   runner: ChildProcessRunner(), port: deliveryPort,
                                   events: AgentActivity(model: agentStatus, notifier: notifier,
                                                         originalPrompt: OriginalKeyPrompt(originals: remainingOriginals)),
                                   keyFiles: keyFiles, originals: remainingOriginals,
                                   onMain: { DispatchQueue.main.async(execute: $0) })
        let listener = AgentListener(service: service)
        switch listener.start() {
        case .listening:
            agentListener = listener
            agentStatus.listening = true
            AppLog.result("agent-listen", host: nil, code: "ok")
        case .unsigned:
            agentStatus.listening = false
            AppLog.result("agent-listen", host: nil, code: "unsigned")
        }
    }

    /// 메모리의 마스터 키를 지우는 자리: 15분 만료(주기 점검) · 화면 잠금 · 종료. 보안 칩 키가 무효면 복구 코드 화면을 연다.
    /// 같은 주기 점검이 열린 동안 10분 지난 삭제 예정 항목을 정리한다(잠겨 있으면 건너뛴다).
    private func watchLock() {
        lock.onNeedsRecovery = { [weak self] in
            DispatchQueue.main.async { self?.openVaultKey() }
        }
        expiryTimer = Timer.scheduledTimer(withTimeInterval: Self.expiryCheckInterval, repeats: true) { [weak self] _ in
            self?.lock.expireIfDue()
            self?.purger.tick()
        }
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in
            self?.lockVault()
            AppLog.result("lock", host: nil, code: "screen-locked")
        }
    }

    private static let expiryCheckInterval: TimeInterval = 15

    /// 10분 지난 삭제 예정 항목을 금고에서 지운다. 지울 것이 없으면 금고 파일을 다시 쓰지 않는다.
    /// 지운 항목의 「원본 남음」 기억도 지운다(그 항목으로는 더 실행하지 않는다).
    private func purgeExpired() {
        guard vault.exists, isUnlocked else { return }
        let now = Date()
        do {
            guard try vault.load().hasExpiredDeletions(at: now) else { return }
            let purged = try vault.update { $0.purge(at: now) }
            AppLog.result("purge", host: nil, code: "ok")
            forgetOriginals(purged)
            refreshModels()
        } catch {
            AppLog.result("purge", host: nil, code: LogCode(error: error))
        }
    }

    private func forgetOriginals(_ itemIDs: [UUID]) {
        do {
            for id in itemIDs { try remainingOriginals.forget(itemID: id) }
        } catch {
            AppLog.result("file-key-original-forget", host: nil, code: LogCode(error: error))
        }
    }

    private func openVaultKey() {
        closePanel()
        if vaultKeyWindow == nil {
            let window = VaultKeyWindowController(vault: vault, lock: lock)
            window.onFinish = { [weak self] in
                self?.enableDefaultBackup()
                self?.purger.vaultUnlocked()
                self?.refreshModels()
            }
            vaultKeyWindow = window
        }
        vaultKeyWindow?.present()
    }

    /// 「Touch ID로 열기」. 확인 대화상자가 떠도 팝오버를 붙잡는다. 앱 재시작 뒤 처음 열면 10분 지난 삭제 예정 항목을 정리한다.
    private func unlock() {
        holdingPanel { unlockVault() }
        refreshModels()
    }

    private func unlockVault() {
        do {
            _ = try vault.load()
            AppLog.result("unlock", host: nil, code: "ok")
            purger.vaultUnlocked()
        } catch {
            AppLog.result("unlock", host: nil, code: LogCode(error: error))
        }
    }

    private func lockNow() {
        lockVault()
        AppLog.result("lock", host: nil, code: "ok")
        refreshModels()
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
        panel.message = "금고 파일 사본을 둘 폴더를 고릅니다. 이 맥 밖(외장 디스크 · 동기화 폴더)이 좋습니다"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            try NookSettings(backupFolderPath: folder.path).save()
            AppLog.result("backup-folder", host: nil, code: "ok")
        } catch {
            AppLog.result("backup-folder", host: nil, code: LogCode(error: error))
            return
        }
        if vault.exists {
            do {
                logBackup(try vault.backUpNow())
            } catch {
                AppLog.result("backup", host: nil, code: LogCode(error: error))
            }
        }
        refreshModels()
    }

    /// 「폴더 열기」: Finder 에서 백업 폴더를 연다.
    private func openBackupFolder() {
        guard let folder = NookSettings.load().backupFolderPath else { return }
        NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: folder)
    }

    /// 상단 바 아이콘 바로 아래에 붙는 패널을 만든다. NSPopover 는 이 맥(macOS 26)에서 상단 바와
    /// 떨어진 자리에 떠서, 위치를 직접 계산하는 테두리 없는 패널로 띄운다.
    private func configurePopover() {
        let actions = StatusPopoverActions(
            openSettings: { [weak self] focus in self?.openSettings(focus: focus) },
            openRegister: { [weak self] in self?.openNewItem() },
            unlock: { [weak self] in self?.unlock() },
            openVaultKey: { [weak self] in self?.openVaultKey() },
            openItem: { [weak self] id in self?.openItem(id) },
            delete: { [weak self] id in self?.holdingPanel { self?.delete(id, from: .popover) } },
            restore: { [weak self] id in self?.holdingPanel { self?.restore(id) } },
            openAccessibilitySettings: { [weak self] in self?.openAccessibilitySettings() },
            update: { [weak self] in self?.launchUpdate() },
            quit: { NSApp.terminate(nil) }
        )
        let panel = StatusPanel(rootView: StatusPopoverView(model: popoverModel, agent: agentStatus, hotKey: GlobalHotKey.label,
                                                            actions: actions))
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
        refreshModels()
        let anchor = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        NSApp.unhide(nil)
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

    /// Touch ID 확인 대화상자가 떠도 팝오버가 닫히지 않게 붙잡고 동작을 실행한다.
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

    /// 팝오버 · 설정의 상태를 새로 읽는다: 목록 · 권한 · 백업 · 어댑터 등록표 · 플러그인 설치본의 버전.
    /// 팝오버를 여는 것만으로 Touch ID 를 묻지 않는다. 잠겨 있으면 목록 대신 「Touch ID로 열기」를 보인다.
    private func refreshModels() {
        // 열린 채 내용이 바뀌면 SwiftUI 갱신이 끝난 다음 차례에 패널 크기를 다시 맞춘다 (#1483).
        defer { DispatchQueue.main.async { [weak self] in self?.panel?.refit() } }
        popoverModel.accessibilityTrusted = Accessibility.isTrusted(prompt: false)
        popoverModel.update = updateState == .idle ? AppUpdater.check() : nil
        var vaultState = VaultSectionState()
        var adapters = AdapterSectionState()
        let access = vaultAccess()
        if case .unlocked(let until) = lock.state { vaultState.unlockedUntil = until }
        if access == .unlocked {
            do {
                let contents = try vault.load()
                vaultState.items = contents.sortedItems
                vaultState.rotationPending = Rotation.pendingItemIDs(contents)
                adapters.locked = false
                adapters.rows = AdapterRow.rows(contents.adapterRegistry) { $0.isCurrent(with: verifier) }
                agentStatus.reconfirm = adapters.rows.filter(\.needsReconfirmation).map(\.name)
            } catch {
                AppLog.result("list", host: nil, code: LogCode(error: error))
                vaultState.access = .unreadable
            }
        }
        if vaultState.access != .unreadable { vaultState.access = access }
        popoverModel.access = vaultState.access
        popoverModel.items = vaultState.items
        popoverModel.pending = vaultState.rotationPending
        let backup = BackupSectionState(folder: NookSettings.load().backupFolderPath,
                                        failed: { if case .failed = vault.lastBackup { return true } else { return false } }())
        if let settings = settingsWindow?.model {
            vaultState.inputTarget = typing.hasTarget
            settings.vault = vaultState
            settings.backup = backup
            settings.adapters = adapters
        }
    }

    private func vaultAccess() -> StatusPopoverModel.VaultAccess {
        guard vault.exists else { return .missing }
        switch lock.state {
        case .locked: return .locked
        case .needsRecovery: return .needsRecovery
        case .unlocked: return .unlocked
        }
    }

    // MARK: 설정

    /// 실행 중인 앱을 Spotlight · Finder · `open -a Nook` 으로 다시 열면 설정 윈도우를 띄운다 (#1507).
    /// 메뉴 막대가 좁아 상단 바 아이콘이 가려지면 팝오버 · 설정에 닿는 입구가 이것뿐이다. 설정의 금고 섹션에 항목 목록이 있다.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(focus: nil)
        return false
    }

    /// 단축키(전역 단축키는 이것 하나): 앞 앱을 기억하고 관리 윈도우(설정의 금고 섹션 · 항목 목록)를 띄운다 (DESIGN.md 「흐름」 단축키 입력, #1507).
    private func openFromHotKey() {
        typing.rememberFrontApp()
        showSettings(focus: .vault)
    }

    /// 아이콘(팝오버의 톱니바퀴 · 안내 줄) · 다시 열기로 연 관리 윈도우. 입력할 앱을 모르므로 기억을 지운다(「입력」은 꺼진다).
    private func openSettings(focus: SettingsSection?) {
        typing.forget()
        showSettings(focus: focus)
    }

    /// 「입력」이 입력하지 않았으면 관리 윈도우를 다시 띄우고 사유를 알린다. 기억한 앱은 그대로 두어 다시 누를 수 있다.
    private func tellNotTyped(_ decision: InputDecision) {
        guard let notice = decision.notice(hotKey: GlobalHotKey.label) else { return }
        showSettings(focus: .vault)
        warnInSettings(notice.title, detail: notice.detail, on: nil)
    }

    private func showSettings(focus: SettingsSection?) {
        closePanel()
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(
                agent: agentStatus,
                vault: VaultSectionActions(
                    unlock: { [weak self] in
                        self?.unlockVault()
                        self?.refreshModels()
                        // Touch ID 대화상자가 닫히면 macOS 가 앞 앱을 되살려 설정 윈도우가 뒤로 간다. 다시 앞으로 가져온다 (#1507).
                        self?.settingsWindow?.present(focus: .vault)
                    },
                    lockNow: { [weak self] in self?.lockNow() },
                    openVaultKey: { [weak self] in self?.openVaultKey() },
                    openImport: { [weak self] in self?.openImport() },
                    openRegister: { [weak self] in self?.openNewItem() },
                    openPurposeReview: { [weak self] in self?.openPurposeReview() },
                    openItem: { [weak self] id in self?.openItem(id) },
                    type: { [weak self] id in self?.typing.type(id) },
                    delete: { [weak self] id in self?.delete(id, from: .settings) },
                    restore: { [weak self] id in self?.restore(id) }),
                backup: BackupSectionActions(changeFolder: { [weak self] in self?.chooseBackupFolder() },
                                             openFolder: { [weak self] in self?.openBackupFolder() }),
                agentActions: AgentSectionActions(
                    openNotificationSettings: {
                        if let url = SystemNotifier.settingsURL { NSWorkspace.shared.open(url) }
                    },
                    refreshAuthorization: { [weak self] in
                        self?.notifier.authorization { allowed in self?.agentStatus.notificationsAllowed = allowed }
                    }),
                adapters: AdapterSectionActions(registerProgram: { [weak self] in self?.chooseProgram() },
                                                reconfirm: { [weak self] kind in self?.reconfirm(kind) }))
        }
        refreshModels()
        settingsWindow?.present(focus: focus)
    }

    /// 「프로그램 등록…」 1단계: 실행 파일을 고른다. 2단계는 이름 · 식별자 · 동작을 넣는 시트다.
    private func chooseProgram() {
        guard let window = settingsWindow?.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "어댑터로"
        panel.message = "에이전트 요청을 받아 대상에 자격 증명을 건넬 실행 파일을 고릅니다. 값은 표준 입력으로만 받습니다"
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            DispatchQueue.main.async { self?.presentProgramSheet(path: url.path) }
        }
    }

    private func presentProgramSheet(path: String) {
        guard let window = settingsWindow?.window else { return }
        let model = ProgramRegistrationModel()
        model.path = path
        let fileName = (path as NSString).lastPathComponent
        model.displayName = fileName
        model.kind = ProgramRegistrationModel.suggestedKind(fileName)
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.contentView = NSHostingView(rootView: ProgramRegistrationView(
            model: model,
            cancel: { [weak self] in self?.endProgramSheet() },
            register: { [weak self] in self?.registerProgram(model) }))
        sheet.contentView?.layoutSubtreeIfNeeded()
        if let size = sheet.contentView?.fittingSize { sheet.setContentSize(size) }
        programSheet = sheet
        window.beginSheet(sheet)
    }

    private func endProgramSheet() {
        if let sheet = programSheet { settingsWindow?.window?.endSheet(sheet) }
        programSheet = nil
    }

    /// 「프로그램 등록…」 2단계: Touch ID 를 받아 등록표에 해시와 함께 넣는다 (DESIGN.md 「흐름」 어댑터 등록).
    private func registerProgram(_ model: ProgramRegistrationModel) {
        do {
            let header = try vault.readHeader()
            try vault.update { contents in
                _ = try contents.registerProgram(kind: AdapterKind(rawValue: model.kind.trimmingCharacters(in: .whitespaces)),
                                                 displayName: model.displayName, path: model.path, actions: model.registeredActions,
                                                 verifier: verifier,
                                                 approve: { [lock] reason in (try? lock.confirm(header, reason: reason)) != nil })
            }
            AppLog.result("adapter-register", host: nil, code: "ok")
            endProgramSheet()
            refreshModels()
        } catch {
            AppLog.result("adapter-register", host: nil, code: LogCode(error: error))
            warnInSettings("프로그램을 등록하지 못했습니다.", detail: Self.registrationReason(error), on: programSheet)
        }
    }

    /// 「다시 확인」: 지금 실행 파일로 다시 고정한다(Touch ID). 확인 전에는 실행하지 않는다.
    private func reconfirm(_ kind: AdapterKind) {
        do {
            let header = try vault.readHeader()
            try vault.update { contents in
                try contents.reconfirmProgram(kind, verifier: verifier,
                                              approve: { [lock] reason in (try? lock.confirm(header, reason: reason)) != nil })
            }
            AppLog.result("adapter-reconfirm", host: nil, code: "ok")
        } catch {
            AppLog.result("adapter-reconfirm", host: nil, code: LogCode(error: error))
            warnInSettings("다시 확인하지 못했습니다.", detail: Self.registrationReason(error), on: nil)
        }
        refreshModels()
    }

    private static func registrationReason(_ error: Error) -> String {
        switch error as? VaultContents.AdapterRegistrationRejection {
        case .invalidKind?: return "식별자는 영문 소문자 · 숫자 · - 만 씁니다."
        case .duplicateKind?: return "같은 식별자의 어댑터가 이미 있습니다."
        case .emptyName?: return "이름을 넣어 주세요."
        case .relativePath?: return "실행 파일은 절대 경로여야 합니다."
        case .unreadable?: return "실행 파일을 읽지 못했습니다."
        case .notApproved?: return "Touch ID 확인을 받지 못했습니다."
        case .unknownProgram?: return "등록한 프로그램이 아닙니다."
        case nil: return LogCode(error: error).text
        }
    }

    private func warnInSettings(_ message: String, detail: String, on sheet: NSWindow?, then: (() -> Void)? = nil) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        if let target = sheet ?? settingsWindow?.window {
            alert.beginSheetModal(for: target) { _ in then?() }
        } else {
            alert.runModal()
            then?()
        }
    }

    // MARK: 항목

    /// 「항목 등록…」. 금고가 열려 있으면 「기존 값 참조」 선택지를 채운다. 잠겨 있으면 저장할 때 Touch ID 를 받는다.
    private func openNewItem() {
        let context = isUnlocked ? ((try? vault.load()).map { EditContext.make($0, editing: nil) } ?? EditContext()) : EditContext()
        openEditor(.new, context: context)
    }

    private func openEditor(_ form: RegisterForm, context: EditContext) {
        closePanel()
        if registerWindow == nil {
            let window = RegisterWindowController(vault: vault, rules: ruleSelection, originals: remainingOriginals,
                                                  confirmTouchID: { [vault, lock] reason in
                                                      try lock.confirm(try vault.readHeader(), reason: reason)
                                                  })
            window.onSaved = { [weak self] id, passwordsApp, notice in
                self?.refreshModels()
                guard let passwordsApp else {
                    self?.openItem(id, notice: notice)
                    return
                }
                self?.openItem(id)
                // 저장 직후에는 이 앱이 앞이라 시스템 알림 배너가 뜨지 않는다. 다시 연 조회 화면에서 알린다 (#1509).
                // 토스트는 이 안내를 닫은 뒤 띄운다. 함께 띄우면 안내를 읽는 사이 사라진다 (#1512).
                self?.warnInSettings(passwordsApp.title, detail: passwordsApp.detail, on: self?.itemViewWindow?.window,
                                     then: { self?.itemViewWindow?.notify(notice) })
            }
            window.onCancelled = { [weak self] id in self?.openItem(id) }
            registerWindow = window
        }
        ruleSelection.reload()
        NSApp.activate(ignoringOtherApps: true)
        registerWindow?.present(form, context: context)
    }

    /// 항목을 열면 조회 화면이 먼저 뜬다 (#1485). 값은 보이지 않는다.
    private func openItem(_ id: UUID, notice: String? = nil) {
        closePanel()
        do {
            let contents = try vault.load()
            guard let item = contents.item(id: id) else {
                AppLog.result("item-open", host: nil, code: "not-found")
                return
            }
            if itemViewWindow == nil {
                itemViewWindow = ItemViewWindowController(edit: { [weak self] id in self?.editItem(id) },
                                                          addReference: { [weak self] id in self?.openReference(id) },
                                                          copy: { [weak self] id, fieldName in self?.copyField(id, fieldName: fieldName) })
            }
            itemViewWindow?.present(item, in: contents, notice: notice)
        } catch {
            AppLog.result("item-open", host: nil, code: LogCode(error: error))
        }
    }

    /// 입력 · 복사로 진입 목적(비밀을 꺼내 쓰기)을 이뤘으면 조회 화면과 관리 윈도우를 닫는다 (#1507 유저 플로우 1 · 2).
    /// 다음 단축키 입력은 새로 연다. 기억한 앱도 지워, 닫힌 뒤 남은 기억으로 입력하지 않는다.
    private func closeAfterPurpose() {
        itemViewWindow?.dismiss()
        settingsWindow?.window?.close()
        typing.forget()
    }

    /// 조회 화면의 「복사」 (#1507). 텍스트 필드 하나를 금고에서 다시 읽어 클립보드 입구로만 넘긴다(숨김 표시 · 60초 뒤 지움).
    /// 파일 키와 삭제 예정 항목은 복사하지 않는다. 타이핑이 아니라서 앞 앱을 보지 않는다.
    private func copyField(_ id: UUID, fieldName: String) {
        do {
            let contents = try vault.load()
            let host = contents.item(id: id)?.destination.webHost
            guard let item = contents.item(id: id), let field = item.field(named: fieldName), FieldCopy.allows(field, of: item) else {
                AppLog.result("copy-field", host: host, code: "not-found")
                return
            }
            SecretClipboard.copyField(try contents.resolved(field))
            AppLog.result("copy-field", host: host, code: "ok")
            closeAfterPurpose()
        } catch {
            AppLog.result("copy-field", host: nil, code: LogCode(error: error))
        }
    }

    /// 금고가 열려 있게 한다. 잠긴 뒤라면 Touch ID 를 받고, 등록된 지문이 바뀌었으면 복구 코드 창을 연다 (EditorOpening).
    private func openVaultForEditing(reason: String) -> Bool {
        switch EditorOpening.decide(lock.state) {
        case .recoveryNeeded:
            openVaultKey()
            return false
        case .touchID:
            do {
                try lock.confirm(try vault.readHeader(), reason: reason)
                purger.vaultUnlocked()
            } catch {
                AppLog.result("edit-open", host: nil, code: LogCode(error: error))
                return false
            }
        case .open:
            break
        }
        return true
    }

    /// 조회 화면의 「수정」. 금고가 잠긴 뒤라면 편집 화면을 열 때마다 Touch ID 를 받는다 (EditorOpening).
    /// 편집 화면은 그 항목과 그 항목이 참조하는 값으로 채운다. 비밀 텍스트 필드 값은 화면에 내지 않는다 (#1426, #1472).
    private func editItem(_ id: UUID) {
        if let reference = referenceWindow, SameItemWindows.conflicts(open: reference.openItemID, requested: id) {
            reference.focus()
            warnInSettings(SameItemWindows.message, detail: SameItemWindows.detail, on: reference.window)
            return
        }
        guard openVaultForEditing(reason: "항목 편집 열기") else { return }
        do {
            let contents = try vault.load()
            guard let item = contents.item(id: id), item.deletedAt == nil else {
                AppLog.result("edit-open", host: nil, code: "not-found")
                return
            }
            itemViewWindow?.dismiss()
            openEditor(.replacing(item, in: contents, pending: Rotation.pending(contents, itemID: item.id),
                                  originals: remainingOriginals.entries(itemID: item.id)),
                       context: EditContext.make(contents, editing: item.id))
        } catch {
            AppLog.result("edit-open", host: nil, code: LogCode(error: error))
        }
    }

    /// 조회 화면의 「참조 추가…」 (#1507). 진입은 항상 항목이다. 항목 목록 열 → 필드 열에서 체크한 값을 가리키는 필드들을 더한다.
    /// 금고 목록이 필요해 잠긴 뒤라면 Touch ID 를 받는다. 저장은 열 보기가 다시 Touch ID 를 받는다.
    private func openReference(_ itemID: UUID) {
        closePanel()
        if let editor = registerWindow, SameItemWindows.conflicts(open: editor.openItemID, requested: itemID) {
            editor.focus()
            warnInSettings(SameItemWindows.message, detail: SameItemWindows.detail, on: editor.window)
            return
        }
        guard openVaultForEditing(reason: "참조 추가 열기") else { return }
        let contents: VaultContents
        do {
            contents = try vault.load()
        } catch {
            AppLog.result("reference-open", host: nil, code: LogCode(error: error))
            return
        }
        guard contents.item(id: itemID)?.deletedAt == nil else {
            AppLog.result("reference-open", host: nil, code: "not-found")
            return
        }
        if referenceWindow == nil {
            let window = ReferenceWindowController(vault: vault, confirmTouchID: { [vault, lock] reason in
                try lock.confirm(try vault.readHeader(), reason: reason)
            })
            window.onSaved = { [weak self] id in
                self?.refreshModels()
                self?.openItem(id)
            }
            window.onCancelled = { [weak self] id in self?.openItem(id) }
            referenceWindow = window
        }
        itemViewWindow?.dismiss()
        referenceWindow?.present(itemID: itemID, contents: contents)
    }

    /// 설정 금고 섹션의 「용도 다시 맞추기…」 (#1507). 필드 이름으로 고른 용도 후보를 시트로 보이고,
    /// 사람이 고른 줄만 Touch ID 를 받은 뒤 한 번에 바꾼다.
    private func openPurposeReview() {
        guard let window = settingsWindow?.window, purposeSheet == nil else { return }
        guard openVaultForEditing(reason: "용도 다시 맞추기 열기") else { return }
        let contents: VaultContents
        do {
            contents = try vault.load()
        } catch {
            AppLog.result("purpose-review", host: nil, code: LogCode(error: error))
            return
        }
        let model = PurposeReviewModel(changes: contents.purposeChanges, contents: contents)
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.contentView = NSHostingView(rootView: PurposeReviewView(
            model: model,
            cancel: { [weak self] in self?.endPurposeSheet() },
            apply: { [weak self] in self?.applyPurposeChanges(model) }))
        sheet.contentView?.layoutSubtreeIfNeeded()
        if let size = sheet.contentView?.fittingSize { sheet.setContentSize(size) }
        purposeSheet = sheet
        settingsWindow?.present(focus: .vault)
        window.beginSheet(sheet)
    }

    private func endPurposeSheet() {
        if let sheet = purposeSheet { settingsWindow?.window?.endSheet(sheet) }
        purposeSheet = nil
    }

    /// 「바꾸기」: Touch ID 를 받은 뒤 고른 줄의 용도를 한 번에 바꾼다. 거절이면 아무것도 바꾸지 않는다.
    private func applyPurposeChanges(_ model: PurposeReviewModel) {
        let chosen = model.chosenChanges
        do {
            let header = try vault.readHeader()
            let applied = try vault.update { contents -> Bool in
                let applied = try contents.applyPurposeChanges(chosen, approve: { [lock] in
                    (try? lock.confirm(header, reason: "용도 \(chosen.count)개 바꾸기")) != nil
                })
                guard applied else { throw NotConfirmed() }
                return applied
            }
            AppLog.result("purpose-review", host: nil, code: applied ? "ok" : "none")
            endPurposeSheet()
            refreshModels()
        } catch is NotConfirmed {
            AppLog.result("purpose-review", host: nil, code: "not-confirmed")
            settingsWindow?.present(focus: nil)
        } catch {
            AppLog.result("purpose-review", host: nil, code: LogCode(error: error))
            warnInSettings("용도를 바꾸지 못했습니다.", detail: LogCode(error: error).text, on: purposeSheet)
        }
    }

    /// 키체인에서 가져오기 (#1469). 앱이 키체인을 직접 읽어 금고에 넣고, 원래 항목은 지우지 않는다.
    private func openImport() {
        closePanel()
        if importWindow == nil {
            let window = ImportWindowController(vault: vault)
            window.onFinish = { [weak self] in self?.refreshModels() }
            importWindow = window
        }
        importWindow?.present()
    }

    /// 항목을 지우면 삭제 예정이 되고(#1485) 그 목록의 ⌘Z 범위에 들어간다. 같은 쓰기에서 10분이 지난 삭제 예정 항목을 금고에서 지운다.
    /// 그 항목만 쓰는 값이 있으면 「항목 › 필드」와 함께 확인받고, 취소하면 지우지 않는다(#1507). 값은 삭제 확정 때 함께 지워진다.
    private func delete(_ id: UUID, from place: ListPlace) {
        do {
            let now = Date()
            let purged = try vault.update { contents -> [UUID] in
                let deleted = contents.delete(id: id, at: now) { names in
                    ValueRemovalConfirm.ask(ValueRemovalNotice.itemDeletion(names))
                }
                guard deleted else { throw NotConfirmed() }
                return contents.purge(at: now)
            }
            AppLog.result("delete", host: nil, code: "ok")
            forgetOriginals(purged)
            switch place {
            case .popover: popoverDeletions.noteDeleted(id)
            case .settings: settingsDeletions.noteDeleted(id)
            }
            let manager = place == .popover ? panel?.undoManager : settingsWindow?.window?.undoManager
            manager?.registerUndo(withTarget: self) { target in target.undoDeletion(in: place) }
            manager?.setActionName("삭제")
        } catch is NotConfirmed {
            AppLog.result("delete", host: nil, code: "not-confirmed")
        } catch {
            AppLog.result("delete", host: nil, code: LogCode(error: error))
        }
        refreshModels()
    }

    /// 삭제 자리의 「복구」.
    private func restore(_ id: UUID) {
        do {
            try vault.update { try $0.restore(id: id, at: Date()) }
            AppLog.result("restore", host: nil, code: "ok")
        } catch {
            AppLog.result("restore", host: nil, code: LogCode(error: error))
        }
        refreshModels()
    }

    /// ⌘Z: 그 목록에서 지운 삭제 예정 항목을 최근 것부터 하나 되살린다. 값 변경 · 회전 · 위임 · 인증 방식 저장은 대상이 아니다.
    private func undoDeletion(in place: ListPlace) {
        var scope = place == .popover ? popoverDeletions : settingsDeletions
        do {
            let restored = try vault.update { contents in scope.undo(in: &contents, at: Date()) }
            switch place {
            case .popover: popoverDeletions = scope
            case .settings: settingsDeletions = scope
            }
            AppLog.result("undo-delete", host: nil, code: restored == nil ? "none" : "ok")
        } catch {
            AppLog.result("undo-delete", host: nil, code: LogCode(error: error))
        }
        refreshModels()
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

