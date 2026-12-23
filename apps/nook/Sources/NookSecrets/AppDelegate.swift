import AppKit
import ApplicationServices
import NookCore
import NookModules
import NookKeychain
import NookUI
import SwiftUI

/// Secrets 모듈 (#1488). 금고 · 자격 증명 입력 · 에이전트 위임을 맡는다.
/// 상단 바 아이콘 · 단축키 · 업데이트는 셸이 맡고, 이 앱은 셸의 신호(ModuleSignal)로 화면을 열고 닫는다.
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 마스터 키를 지문(보안 칩 키) · 복구 코드로 풀고 승인 윈도우 15분 동안만 메모리에 둔다 (ADR-0053, #1467).
    private let lock = VaultLock(store: SecureEnclaveKeyStore())
    /// 모든 항목과 (이전 회전이 남긴) 보류의 원천 (ADR-0053). 쓸 때마다 설정 파일의 백업 폴더로 복사한다. 설정이 없으면 기본 폴더로 켠다 (#1473).
    private lazy var vault = VaultFile(keySource: lock, backup: VaultBackup { NookSettings.load().backupFolder })
    /// 원본이 아직 남은 파일 키 (#1479). 등록 화면이 저장할 때 적고, 그 파일 키로 에이전트 요청이 성공한 뒤 원본을 지울지 물을 때 읽는다.
    private let remainingOriginals = RemainingOriginals()
    private var agentListener: AgentListener?
    private var vaultKeyWindow: VaultKeyWindowController?
    private var expiryTimer: Timer?
    /// 셸의 신호를 받는 자리. 놓으면 받지 않는다.
    private var signals: [AnyObject] = []
    /// 셸에 마지막으로 알린 상태. 바뀌었을 때만 다시 알린다.
    private var reportedStatus: VaultStatusLine?
    /// 에이전트 상태(요청 받음 · 알림 권한 · 최근 실행 · 다시 확인할 어댑터). 금고 윈도우의 설정이 본다. 메모리에만 둔다.
    private let agentStatus = AgentStatusModel()
    private var registerWindow: RegisterWindowController?
    /// 참조 추가 열 보기 (#1507). 조회 화면의 「참조 추가」가 연다.
    private var referenceWindow: ReferenceWindowController?
    private var purposeSheet: NSWindow?
    private var itemViewWindow: ItemViewWindowController?
    private var settingsWindow: SettingsWindowController?
    private var programSheet: NSWindow?
    private var vaultClosing: NSObjectProtocol?
    private var importWindow: ImportWindowController?
    /// 단축키 입력 (#1507). 단축키 때 앞 앱을 기억하고 금고 윈도우의 「입력」으로 타이핑한다.
    private lazy var typing: TypingController = {
        let typing = TypingController(vault: vault, port: deliveryPort)
        typing.onRefused = { [weak self] decision in self?.tellNotTyped(decision) }
        typing.onTyped = { [weak self] in self?.closeAfterPurpose() }
        return typing
    }()
    /// ⌘Z 범위: 금고 윈도우 목록에서 지운 삭제 예정 항목 (#1485). 삭제는 금고 윈도우에만 있다 (#1552).
    private var deletions = DeletionScope()
    /// 10분 지난 삭제 예정 항목 정리: 금고를 열 때마다, 그리고 열린 동안의 주기 점검 (#1485). 잠겨 있으면 Touch ID 를 묻지 않고 건너뛴다.
    private lazy var purger = DeletionPurger(isUnlocked: { [weak self] in self?.isUnlocked ?? false },
                                             purge: { [weak self] in self?.purgeExpired() })
    private let verifier = SystemExecutableVerifier()
    /// 에이전트 실행 · 거부 알림.
    private let notifier = SystemNotifier()
    /// 파일 키를 실행 동안만 꺼내 두는 자리. SSH 어댑터가 쓴다 (#1479, #1485).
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
        observeShell()

        // 손쉬운 사용 목록에는 앱이 한 번 요청해야 올라간다. 권한이 없으면 시작할 때 요청해
        // 목록에 올리고 macOS 의 안내 대화상자를 띄운다. 이미 켜져 있으면 아무것도 띄우지 않는다.
        _ = Accessibility.isTrusted(prompt: true)

        watchLock()
        startAgentListener()
        // 시작할 때는 금고가 잠겨 있어 10분 지난 삭제 예정 항목을 정리하지 않는다(Touch ID 를 묻지 않는다). 잠금을 풀 때 한다.
        if vault.exists { enableDefaultBackup() }
        // 꺼져 있을 때 셸이 이 인자로 띄운다. open 신호를 받은 것과 같다.
        if CommandLine.arguments.contains("--open") { openFromHotKey() }
        // 금고가 없으면 만들기 화면이 맨 앞에 온다. 사람이 이 모듈을 설치했을 때만 여기에 온다.
        if !vault.exists { openVaultKey() }
        reportStatus()
    }

    // MARK: 셸

    /// 셸의 신호. 같은 로그인 세션의 아무 프로세스나 보낼 수 있어 화면을 열고 닫는 일과 종료만 한다. 금고는 Touch ID 가 지킨다.
    private func observeShell() {
        signals = [
            ModuleSignal.open.observe(.secrets) { [weak self] _ in self?.openFromHotKey() },
            // 셸의 앱 화면 톱니바퀴: 금고 설정 (#1552).
            ModuleSignal.settings.observe(.secrets) { [weak self] _ in self?.openSettings(focus: .vault) },
            ModuleSignal.report.observe(.secrets) { [weak self] _ in self?.reportStatus(always: true) },
            // 금고 잠금은 applicationWillTerminate 가 한다.
            ModuleSignal.quit.observe(.secrets) { _ in NSApp.terminate(nil) },
        ]
    }

    /// 상태 한 줄을 셸에 알린다. 정해진 문구뿐이고 항목 이름 · 개수 · 값은 싣지 않는다.
    private func reportStatus(always: Bool = false) {
        let line = VaultStatusLine.of(vaultExists: vault.exists, lock: lock.state, accessibilityTrusted: Accessibility.isTrusted(prompt: false))
        guard always || line != reportedStatus else { return }
        reportedStatus = line
        let level: ModuleStatus.Level
        switch line {
        case .unlocked: level = .ok
        case .locked: level = .idle
        case .missing, .needsRecovery, .accessibilityOff: level = .attention
        }
        ModuleSignal.status.post(.secrets, ModuleStatus(level: level, text: line.text, version: RunningApp.version).info)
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

    /// 금고를 잠근다. 잠근 뒤 에이전트 요청은 다시 Touch ID 를 묻는다.
    private func lockVault() {
        lock.lock()
        reportStatus()
    }

    private var isUnlocked: Bool {
        if case .unlocked = lock.state { return true }
        return false
    }

    /// nook secrets 명령의 XPC 요청을 받는다. 대상에 닿는 길은 자격 증명 전달 포트뿐이다.
    /// 시작할 때 지난 실행(비정상 종료)이 남긴 파일 키 임시 파일을 지운다. 리스너를 열기 전이라 실행 중인 명령이 없다 (#1479).
    private func startAgentListener() {
        keyFiles.removeLeftovers()
        // 이전 버전이 남긴 사용 기록 파일을 지운다. 최근 실행은 앱 메모리에만 둔다 (#1485).
        do {
            try PreviousUsageLog.remove()
        } catch {
            AppLog.result("usage-log-remove", host: nil, code: LogCode(error: error))
        }
        let service = AgentService(vault: LockedVault(vault: vault, lock: lock), port: deliveryPort,
                                   events: AgentActivity(model: agentStatus, notifier: notifier,
                                                         originalPrompt: OriginalKeyPrompt(originals: remainingOriginals)),
                                   originals: remainingOriginals,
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
        lock.onTouchIDUnavailable = { [weak self] cause in
            DispatchQueue.main.async { self?.vaultKeyScreen().presentWithoutTouchID(cause) }
        }
        lock.onUnlock = { [weak self] in
            DispatchQueue.main.async {
                self?.purger.tick()
                self?.migrateLegacyVault()
            }
        }
        expiryTimer = Timer.scheduledTimer(withTimeInterval: Self.expiryCheckInterval, repeats: true) { [weak self] _ in
            self?.lock.expireIfDue()
            self?.purger.tick()
            // 만료 · 에이전트 승인으로 열림 · 시스템 설정에서 바꾼 권한은 따로 알려 주는 자리가 없어 여기서 본다.
            self?.reportStatus()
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
        VaultMigrationCopy.removeExpired(beside: vault.url, at: now)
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
        vaultKeyScreen().present()
    }

    private func vaultKeyScreen() -> VaultKeyWindowController {
        if let vaultKeyWindow { return vaultKeyWindow }
        let window = VaultKeyWindowController(vault: vault, lock: lock)
        window.onFinish = { [weak self] in
            self?.enableDefaultBackup()
            self?.refreshModels()
        }
        vaultKeyWindow = window
        return window
    }

    /// 금고를 연다(Touch ID 또는 Mac 암호). 열면 바로 10분 지난 삭제 예정 항목을 정리한다.
    private func unlockVault() {
        do {
            _ = try vault.load()
            AppLog.result("unlock", host: nil, code: "ok")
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

    private let windowedApp = WindowedApp()

    /// 금고 윈도우의 상태를 새로 읽는다: 목록 · 권한 · 백업 · 어댑터 등록표. 셸에 알릴 상태도 여기서 본다.
    private func refreshModels() {
        reportStatus()
        var vaultState = VaultSectionState()
        vaultState.accessibilityOff = !Accessibility.isTrusted(prompt: false)
        var adapters = AdapterSectionState()
        let access = vaultAccess()
        if case .unlocked(let until) = lock.state { vaultState.unlockedUntil = until }
        if access == .unlocked {
            do {
                let contents = try vault.load()
                vaultState.items = contents.sortedItems
                vaultState.urls = contents.loginURLs
                vaultState.tags = contents.tags
                adapters.locked = false
                adapters.rows = AdapterRow.rows(contents.adapterRegistry) { $0.isCurrent(with: verifier) }
                agentStatus.reconfirm = adapters.rows.filter(\.needsReconfirmation).map(\.name)
            } catch {
                AppLog.result("list", host: nil, code: LogCode(error: error))
                vaultState.access = .unreadable
            }
        }
        if vaultState.access != .unreadable { vaultState.access = access }
        if vault.exists { vaultState.policy = try? lock.policy(vault) }
        let backup = BackupSectionState(folder: NookSettings.load().backupFolderPath,
                                        failed: { if case .failed = vault.lastBackup { return true } else { return false } }())
        if let settings = settingsWindow?.model {
            settings.vault = vaultState
            settings.backup = backup
            settings.adapters = adapters
        }
    }

    private func vaultAccess() -> VaultAccess {
        guard vault.exists else { return .missing }
        switch lock.state {
        case .locked: return .locked
        case .needsRecovery: return .needsRecovery
        case .unlocked: return .unlocked
        }
    }

    // MARK: 설정

    /// 실행 중인 앱을 Spotlight · Finder · `open -a "Nook Secrets"` 로 다시 열면 금고 윈도우를 띄운다 (#1507).
    /// 메뉴 막대가 좁아 상단 바 아이콘이 가려지면 셸의 앱 화면에 닿을 수 없어, 이것이 입구다. 첫 화면에 항목 목록이 있다.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Dock 아이콘을 눌렀고 열린 윈도우가 있으면 그것을 앞으로 가져온다. 보던 화면을 바꾸지 않는다.
        if NSApp.windows.contains(where: { $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) }) { return true }
        openSettings(focus: nil)
        return false
    }

    /// ⌘Q. 윈도우를 모두 닫고 상단 바에는 남는다. 저장하지 않은 값이 있는 편집 화면은 닫기 전에 묻는다.
    @objc func closeAllWindows(_ sender: Any?) {
        for window in NSApp.windows where window.isVisible && window.styleMask.contains(.closable) { window.performClose(sender) }
    }

    /// 셸의 open 신호(단축키 · 시작 버튼). 금고 윈도우를 여는 전역 단축키는 이것 하나다: 신호를 받은 순간의 앞 앱을 기억하고 금고 윈도우(항목 목록)를 띄운다 (docs/design/secrets.md 「흐름」 단축키 입력, #1507).
    private func openFromHotKey() {
        typing.rememberFrontApp()
        showSettings(focus: nil)
    }

    /// 셸의 settings 신호(앱 화면의 톱니바퀴) · 다시 열기로 연 금고 윈도우. 「입력」은 단축키로 열었을 때와 같다.
    private func openSettings(focus: SettingsSection?) {
        showSettings(focus: focus)
    }

    /// 「입력」이 입력하지 않았으면 금고 윈도우를 다시 띄우고 사유를 알린다. 기억한 앱은 그대로 두어 다시 누를 수 있다.
    private func tellNotTyped(_ decision: InputDecision) {
        guard let notice = decision.notice() else { return }
        showSettings(focus: nil)
        warnInSettings(notice.title, detail: notice.detail, on: nil)
    }

    private func showSettings(focus: SettingsSection?) {
        // 어느 화면에서 열었는지는 지금 앞 화면으로 본다.
        let screen = NSScreen.main
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(
                agent: agentStatus,
                vault: VaultSectionActions(
                    unlock: { [weak self] in
                        self?.unlockVault()
                        self?.refreshModels()
                        self?.settingsWindow?.present(focus: nil)
                    },
                    lockNow: { [weak self] in self?.lockNow() },
                    openVaultKey: { [weak self] in self?.openVaultKey() },
                    openRegister: { [weak self] in self?.openNewItem() },
                    openItem: { [weak self] id in self?.openItem(id) },
                    type: { [weak self] id in self?.typing.type(id) },
                    delete: { [weak self] id in self?.delete(id) },
                    restore: { [weak self] id in self?.restore(id) },
                    openAccessibilitySettings: { [weak self] in self?.openAccessibilitySettings() },
                    rename: { [weak self] id, name in self?.rename(id, to: name) },
                    tags: tagActions),
                upkeep: VaultUpkeepActions(setTouchIDOnly: { [weak self] on in self?.setTouchIDOnly(on) },
                                           openImport: { [weak self] in self?.openImport() },
                                           checkRecoveryCode: { [weak self] in self?.vaultKeyScreen().presentCheck() },
                                           openPurposeReview: { [weak self] in self?.openPurposeReview() }),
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
            vaultClosing = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: settingsWindow?.window, queue: .main
            ) { [weak self] _ in self?.typing.vaultDidClose() }
        }
        refreshModels()
        // 금고 설정 「에이전트」 섹션의 알림 상태 줄이 보는 값이라, 금고 윈도우를 열 때마다 새로 본다(첫 화면 안내는 없다, #1552).
        notifier.authorization { [weak self] allowed in self?.agentStatus.notificationsAllowed = allowed }
        settingsWindow?.present(focus: focus, on: screen)
        typing.vaultDidOpen()
        // 금고 윈도우를 연 것은 금고를 쓰겠다는 뜻이다. 잠겨 있으면 「금고 열기」를 한 번 더 누르게 하지 않고 바로 인증을 띄운다 (#1552).
        // 설정 섹션으로 연 경우(백업 · 에이전트 안내)는 금고를 열 필요가 없어 띄우지 않는다. 취소하면 잠긴 채 「금고 열기」가 남는다.
        if focus == nil, vaultAccess() == .locked {
            DispatchQueue.main.async { [weak self] in
                self?.unlockVault()
                self?.refreshModels()
            }
        }
    }

    /// 「프로그램 등록」 1단계: 실행 파일을 고른다. 2단계는 이름 · 식별자 · 동작을 넣는 시트다.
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
        let sheet = GlassWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.onEscape = { [weak self] in self?.endProgramSheet(); return true }
        sheet.setGlassContent(ProgramRegistrationView(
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

    /// 「프로그램 등록」 2단계: Touch ID 를 받아 등록표에 해시와 함께 넣는다 (docs/design/secrets.md 「흐름」 어댑터 등록).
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

    /// 목록에서 바로 고친 이름을 저장한다 (#1571). 그 항목의 편집 화면이 열려 있으면 편집 화면의 저장이 이전 이름으로 덮어, 먼저 닫게 한다.
    private func rename(_ id: UUID, to name: String) {
        if SameItemWindows.conflicts(open: registerWindow?.openItemID, requested: id) || SameItemWindows.conflicts(open: referenceWindow?.openItemID, requested: id) {
            warnInSettings(SameItemWindows.message, detail: SameItemWindows.detail, on: nil)
            return
        }
        do {
            try vault.update { try $0.renameItem(id: id, to: name) }
            AppLog.result("item-rename", host: nil, code: "ok")
            refreshModels()
        } catch {
            AppLog.result("item-rename", host: nil, code: LogCode(error: error))
            warnInSettings("이름을 바꾸지 못했습니다.", detail: LogCode(error: error).text, on: nil)
        }
    }

    /// 태그 만들기 · 이름 · 순서 · 삭제 (#1571). 금고에 바로 저장하고 목록을 새로 읽는다. 로그에 태그 이름은 남기지 않는다.
    private lazy var tagActions = TagActions(
        create: { [weak self] name, position in self?.changeTags { try $0.createTag(name, at: position) } ?? .failure(TagFailure(text: "앱이 종료되는 중입니다")) },
        rename: { [weak self] id, name in self?.changeTags { try $0.renameTag(id: id, to: name) }.failure },
        move: { [weak self] id, position in self?.changeTags { try $0.moveTag(id: id, to: position) }.failure },
        delete: { [weak self] id in self?.changeTags { $0.deleteTag(id: id) }.failure })

    private func changeTags<Value>(_ change: (inout VaultContents) throws -> Value) -> Result<Value, TagFailure> {
        do {
            let value = try vault.update(change)
            AppLog.result("tags", host: nil, code: "ok")
            refreshModels()
            return .success(value)
        } catch let rejection as VaultTag.Rejection {
            AppLog.result("tags", host: nil, code: "rejected")
            return .failure(TagFailure(text: rejection.text))
        } catch {
            AppLog.result("tags", host: nil, code: LogCode(error: error))
            return .failure(TagFailure(text: "저장하지 못했습니다: \(LogCode(error: error).text)"))
        }
    }

    /// 「항목 등록」 (#1558). 필드마다 기존 값에 연결할 수 있어 금고를 먼저 연다. 잠겨 있으면 여기서 인증을 받는다.
    private func openNewItem() {
        guard openVaultForEditing(reason: "항목 등록 열기") else { return }
        do {
            openEditor(.creating(.login), context: EditContext.make(try vault.load(), editing: nil))
        } catch {
            AppLog.result("register-open", host: nil, code: LogCode(error: error))
        }
    }

    private func openEditor(_ form: RegisterForm, context: EditContext) {
        if registerWindow == nil {
            let window = RegisterWindowController(vault: vault, tagActions: tagActions, originals: remainingOriginals,
                                                  confirmTouchID: { [vault, lock] reason in
                                                      try lock.confirm(try vault.readHeader(), reason: reason)
                                                  })
            window.onSaved = { [weak self] id, passwordsApp in
                self?.refreshModels()
                self?.openItem(id)
                // 저장 직후에는 이 앱이 앞이라 시스템 알림 배너가 뜨지 않는다. 다시 연 조회 화면에서 알린다 (#1509).
                guard let passwordsApp else { return }
                self?.warnInSettings(passwordsApp.title, detail: passwordsApp.detail, on: self?.itemViewWindow?.window)
            }
            window.onCancelled = { [weak self] id in self?.openItem(id) }
            registerWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        registerWindow?.present(form, context: context)
    }

    /// 항목을 열면 조회 화면이 먼저 뜬다 (#1485). 값은 보이지 않는다.
    private func openItem(_ id: UUID, notice: String? = nil) {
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

    /// 입력으로 진입 목적(비밀을 넣기)을 이뤘으면 조회 화면과 금고 윈도우를 닫는다 (#1507 유저 플로우 1). 복사는 닫지 않는다 (#1564).
    private func closeAfterPurpose() {
        itemViewWindow?.dismiss()
        settingsWindow?.window?.close()
    }

    /// 조회 화면의 「복사」 (#1507). 텍스트 필드 하나를 금고에서 다시 읽어 클립보드 입구로만 넘긴다(숨김 표시 · 60초 뒤 지움).
    /// 상세에서 복사하는 항목은 필드가 여럿일 때가 많아 윈도우를 닫지 않고 토스트로만 알린다 (#1564).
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
            itemViewWindow?.notify(FieldCopy.notice(fieldName))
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
            guard let item = contents.item(id: id), item.deletionRequestedAt == nil else {
                AppLog.result("edit-open", host: nil, code: "not-found")
                return
            }
            itemViewWindow?.dismiss()
            openEditor(.replacing(item, in: contents,
                                  originals: remainingOriginals.entries(itemID: item.id)),
                       context: EditContext.make(contents, editing: item.id))
        } catch {
            AppLog.result("edit-open", host: nil, code: LogCode(error: error))
        }
    }

    /// 조회 화면의 「참조 추가」 (#1507). 진입은 항상 항목이다. 항목 목록 열 → 필드 열에서 체크한 값을 가리키는 필드들을 더한다.
    /// 금고 목록이 필요해 잠긴 뒤라면 Touch ID 를 받는다. 저장은 열 보기가 다시 Touch ID 를 받는다.
    private func openReference(_ itemID: UUID) {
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
        guard contents.item(id: itemID)?.deletionRequestedAt == nil else {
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

    /// 설정 금고 섹션의 「용도 다시 맞추기」 (#1507). 필드 이름으로 고른 용도 후보를 시트로 보이고,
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
        let sheet = GlassWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.onEscape = { [weak self] in self?.endPurposeSheet(); return true }
        sheet.setGlassContent(PurposeReviewView(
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
            settingsWindow?.present(focus: .vault)
        } catch {
            AppLog.result("purpose-review", host: nil, code: LogCode(error: error))
            warnInSettings("용도를 바꾸지 못했습니다.", detail: LogCode(error: error).text, on: purposeSheet)
        }
    }

    /// 인증 방식을 고르기 전 금고를 기본(Touch ID 또는 Mac 암호)으로 옮긴다 (ADR-0061). 열린 직후 한 번이고 더 묻지 않는다.
    /// 실패하면 금고는 그대로 Touch ID 만으로 열리고 다음에 열 때 다시 옮긴다.
    private func migrateLegacyVault() {
        do {
            if try lock.migrateLegacy(vault) { AppLog.result("unlock-policy-migrate", host: nil, code: "ok") }
        } catch {
            AppLog.result("unlock-policy-migrate", host: nil, code: LogCode(error: error))
        }
    }

    /// 설정 금고 섹션의 「Touch ID 만으로 열기」 (ADR-0061). 지금 방식으로 한 번 확인받고 새 방식의 보안 칩 키로 다시 감싼다.
    /// 취소하면 아무것도 바꾸지 않는다.
    private func setTouchIDOnly(_ on: Bool) {
        let target: UnlockPolicy = on ? .touchIDOnly : .touchIDOrPassword
        do {
            try lock.changePolicy(vault, to: target, reason: on ? "Touch ID 만으로 열기 켜기" : "Touch ID 만으로 열기 끄기")
            AppLog.result("unlock-policy", host: nil, code: "ok")
        } catch EnclaveFailure.cancelled {
            AppLog.result("unlock-policy", host: nil, code: "cancelled")
        } catch {
            AppLog.result("unlock-policy", host: nil, code: LogCode(error: error))
            warnInSettings("인증 방식을 바꾸지 못했습니다.", detail: LogCode(error: error).text, on: nil)
        }
        refreshModels()
        settingsWindow?.present(focus: .vault)
    }

    /// 키체인에서 가져오기 (#1469). 앱이 키체인을 직접 읽어 금고에 넣고, 원래 항목은 지우지 않는다.
    private func openImport() {
        if importWindow == nil {
            let window = ImportWindowController(vault: vault)
            window.onFinish = { [weak self] in self?.refreshModels() }
            importWindow = window
        }
        importWindow?.present()
    }

    /// 항목을 지우면 삭제 예정이 되고(#1485) 그 목록의 ⌘Z 범위에 들어간다. 같은 쓰기에서 10분이 지난 삭제 예정 항목을 금고에서 지운다.
    /// 그 항목만 쓰는 값이 있으면 「항목 › 필드」와 함께 확인받고, 취소하면 지우지 않는다(#1507). 값은 삭제 확정 때 함께 지워진다.
    private func delete(_ id: UUID) {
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
            deletions.noteDeleted(id)
            let manager = settingsWindow?.window?.undoManager
            manager?.registerUndo(withTarget: self) { target in target.undoDeletion() }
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
    private func undoDeletion() {
        var scope = deletions
        do {
            let restored = try vault.update { contents in scope.undo(in: &contents, at: Date()) }
            deletions = scope
            AppLog.result("undo-delete", host: nil, code: restored == nil ? "none" : "ok")
        } catch {
            AppLog.result("undo-delete", host: nil, code: LogCode(error: error))
        }
        refreshModels()
    }

    private func openAccessibilitySettings() {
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

