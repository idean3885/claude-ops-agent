import AppKit
import Combine
import NookModules
import NookUI

/// 셸 (docs/design/nook.md, #1488): 상단 바 아이콘 · 팝오버 탭 · 전역 단축키 · 모듈 설치/제거 · 업데이트.
/// 기능은 모듈이 맡는다. 모듈과는 ModuleSignal 로만 말하고, 금고 · 화면 녹화 코드를 싣지 않는다.
final class ShellDelegate: NSObject, NSApplicationDelegate {
    private let model = ShellModel()
    private lazy var updates = UpdateFlow(model: model)
    private lazy var installer = ModuleInstaller(model: model) { [weak self] in self?.refreshInstalled() }
    private var statusItem: NSStatusItem?
    private var panel: StatusPanel?
    private var outsideClickMonitor: Any?
    private var iconPressMonitor: Any?
    private var iconPressedAt: TimeInterval?
    private var toggle = PanelToggle()
    private let captureWatch = CaptureWatch()
    /// 팝오버를 띄운 자리. 탭을 바꾸면 같은 자리에 이어서 띄운다.
    private var anchor: NSRect?
    /// 띄우는 중인 모듈에 보낼 신호. 모듈의 첫 상태 신호를 받으면 보낸다. 새 일이 생기면 잊는다.
    private var pending: (signal: ModuleSignal, module: Module, info: [String: String], timeout: Timer)?
    private static let launchLimit: TimeInterval = 10
    private var hotKeys: [String: GlobalHotKey] = [:]
    private var signals: [AnyObject] = []
    private var modelChanges: AnyCancellable?
    private static let lastTabKey = "lastTab"

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        configurePanel()
        observeModules()
        refreshInstalled()
        for module in model.installed {
            if !module.launchedByAgent { ModuleLauncher.standby(module) }
            ModuleSignal.report.post(module)
        }
        // 업데이트로 다시 시작했으면 홈을 열어 끝난 것을 보인다. 아이콘이 상단 바에 자리를 잡은 뒤에 띄운다.
        if updates.resume() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self else { return }
                self.anchor = self.iconAnchor()
                self.open(.home)
            }
        }
        updates.watchReleases()
    }

    /// 아이콘이 가려져도 앱 다시 열기(Finder · Spotlight)로 홈에 닿는다. 아이콘 자리를 믿을 수 없어 화면 가운데에 띄운다.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        closeCurrent()
        refreshInstalled()
        anchor = centerAnchor()
        open(.home)
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        InstalledModules().all.forEach { ModuleSignal.quit.post($0) }
    }

    // MARK: 상단 바 아이콘

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = StatusIcon.make()
        item.button?.target = self
        item.button?.action = #selector(iconClicked)
        statusItem = item
        // 동작은 뗄 때 불린다. 모듈 팝오버는 누를 때 닫히므로 누른 순간을 적어 둔다.
        iconPressMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            if let self, let window = self.statusItem?.button?.window, event.window === window { self.iconPressedAt = event.timestamp }
            return event
        }
    }

    @objc private func iconClicked() {
        let pressedAt = iconPressedAt ?? ProcessInfo.processInfo.systemUptime
        iconPressedAt = nil
        switch toggle.click(pressedAt: pressedAt) {
        case .ignore:
            break
        case .close:
            closeCurrent()
        case .open:
            refreshInstalled()
            anchor = iconAnchor()
            let saved = UserDefaults.standard.string(forKey: Self.lastTabKey).map { ["tab": $0] } ?? [:]
            open(PanelTab.initial(saved: saved, installed: model.installed))
        }
    }

    private func iconAnchor() -> NSRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    /// 화면 가운데 위쪽의 한 점. 팝오버는 이 아래에 뜬다.
    private func centerAnchor() -> NSRect {
        let visible = NSScreen.main?.visibleFrame ?? .zero
        return NSRect(x: visible.midX, y: visible.minY + visible.height * 0.8, width: 1, height: 1)
    }

    // MARK: 팝오버

    private func configurePanel() {
        let actions = ShellActions(
            select: { [weak self] in self?.select($0) },
            open: { [weak self] in
                self?.closePanel()
                self?.start($0)
            },
            install: { [weak self] in self?.installer.submit(.install, $0) },
            remove: { [weak self] in
                self?.model.confirming = nil
                self?.installer.submit(.remove, $0)
            },
            update: { [weak self] in self?.updates.start() },
            quit: { NSApp.terminate(nil) }
        )
        let panel = StatusPanel(rootView: ShellPanelView(model: model, actions: actions))
        NotificationCenter.default.addObserver(self, selector: #selector(focusMoved), name: NSWindow.didResignKeyNotification, object: panel)
        // 열려 있는 동안 줄이 늘거나 줄면 크기를 다시 맞춘다. 값이 바뀐 다음 차례여야 새 크기가 나온다.
        modelChanges = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak panel] in panel?.refit() }
        panel.onCancel = { [weak self] in self?.closePanel() }
        captureWatch.onEnd = { [weak panel] in panel?.takeFocusBack() }
        self.panel = panel
    }

    /// 사람이 고른 탭을 연다. 다음에 아이콘을 누르면 이 탭이 열린다.
    private func select(_ tab: PanelTab) {
        UserDefaults.standard.set(tab.info["tab"], forKey: Self.lastTabKey)
        open(tab)
    }

    private func open(_ tab: PanelTab) {
        let anchor = self.anchor ?? iconAnchor() ?? centerAnchor()
        self.anchor = anchor
        dropPending()
        if case .module(let module) = tab, module.drawsPanel {
            closePanel()
            toggle.opened(.module(module))
            deliver(.panel, to: module, PanelAnchor.info(anchor))
            return
        }
        model.tab = tab
        model.confirming = nil
        updates.check()
        switch tab {
        case .home: model.installed.forEach { ModuleSignal.report.post($0) }
        case .module(let module): ModuleSignal.report.post(module)
        }
        showPanel(below: anchor)
    }

    private func showPanel(below anchor: NSRect) {
        guard let panel, !panel.isVisible else { return }
        toggle.opened(.shell)
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.show(below: anchor)
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.focusMoved()
        }
    }

    /// 다른 곳을 눌렀거나 초점이 옮겨 갔다. 캡처가 가져간 것이면 열린 그대로 둔다.
    @objc private func focusMoved() {
        if !captureWatch.isCapturing { closePanel() }
    }

    private func closePanel() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        toggle.closed(.shell, at: ProcessInfo.processInfo.systemUptime)
    }

    /// 지금 떠 있는 팝오버를 닫는다. 셸의 것이면 직접, 모듈의 것이면 신호로.
    private func closeCurrent() {
        dropPending()
        switch toggle.owner {
        case .shell:
            closePanel()
        case .module(let module):
            ModuleSignal.closePanel.post(module)
            toggle.closed(.module(module), at: ProcessInfo.processInfo.systemUptime)
        case nil:
            break
        }
    }

    // MARK: 모듈

    /// 설치 자리를 새로 읽고 탭 · 단축키를 맞춘다.
    private func refreshInstalled() {
        let installed = InstalledModules().all
        guard installed != model.installed else { return }
        model.installed = installed
        if case .module(let module) = model.tab, !installed.contains(module) { model.tab = .home }
        let ids = Set(installed.map(\.id))
        model.statuses = model.statuses.filter { ids.contains($0.key) }
        hotKeys = hotKeys.filter { ids.contains($0.key) }
        for module in installed where hotKeys[module.id] == nil {
            let hotKey = GlobalHotKey(module.hotKey)
            let status = hotKey.register { [weak self] in self?.start(module) }
            ShellLog.result("hotkey-register", module, code: ShellLog.Code(status: status))
            hotKeys[module.id] = hotKey
        }
    }

    /// 모듈의 주 동작을 시작한다(단축키 · 시작 버튼). 단축키로 캡처하면 팝오버도 다른 화면처럼 그대로 두고 찍는다.
    private func start(_ module: Module) {
        if module != .capture { closePanel() }
        deliver(.open, to: module)
    }

    private func deliver(_ signal: ModuleSignal, to module: Module, _ info: [String: String] = [:]) {
        dropPending()
        if ModuleLauncher.deliver(signal, to: module, info, onFailure: { [weak self] in self?.launchFailed(module) }) { return }
        let timeout = Timer.scheduledTimer(withTimeInterval: Self.launchLimit, repeats: false) { [weak self] _ in self?.launchFailed(module) }
        pending = (signal, module, info, timeout)
    }

    private func dropPending() {
        pending?.timeout.invalidate()
        pending = nil
    }

    /// 눌러도 아무 일이 없으면 이유를 알 수 없으므로 홈에 보인다.
    private func launchFailed(_ module: Module) {
        closeCurrent()
        model.failure = ModuleFailure(module: module, text: "띄우지 못했습니다. 제거한 뒤 다시 설치하세요")
        open(.home)
    }

    private func observeModules() {
        for module in Module.all {
            signals.append(ModuleSignal.status.observe(module) { [weak self] in self?.received(ModuleStatus($0), from: module) })
            signals.append(ModuleSignal.panelClosed.observe(module) { [weak self] _ in
                self?.toggle.closed(.module(module), at: ProcessInfo.processInfo.systemUptime)
            })
            signals.append(ModuleSignal.selectTab.observe(module) { [weak self] in self?.moduleSelected(PanelTab($0), from: module) })
        }
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(appTerminated),
                                                          name: NSWorkspace.didTerminateApplicationNotification, object: nil)
    }

    private func received(_ status: ModuleStatus?, from module: Module) {
        // 설치 명령이 셸보다 나중에 놓은 모듈도 이때 탭과 단축키를 얻는다.
        refreshInstalled()
        guard model.installed.contains(module) else { return }
        if let status { model.statuses[module.id] = status }
        // 상태를 알린 모듈은 신호를 받을 수 있다. 시작을 마쳤다는 표시는 이보다 늦을 수 있어 다시 묻지 않는다.
        if let pending, pending.module == module {
            dropPending()
            ModuleLauncher.send(pending.signal, to: module, pending.info)
        }
    }

    private func moduleSelected(_ tab: PanelTab?, from module: Module) {
        guard let tab else { return }
        if case .module(let target) = tab, !model.installed.contains(target) { return }
        toggle.closed(.module(module), at: ProcessInfo.processInfo.systemUptime)
        select(tab)
    }

    /// 끝난 모듈의 마지막 상태를 지운다. 남겨 두면 떠 있지 않은데 「준비됨」으로 보인다.
    @objc private func appTerminated(_ notification: Notification) {
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard let module = Module.all.first(where: { $0.bundleID == app?.bundleIdentifier }) else { return }
        model.statuses[module.id] = nil
        toggle.closed(.module(module), at: ProcessInfo.processInfo.systemUptime)
    }
}
