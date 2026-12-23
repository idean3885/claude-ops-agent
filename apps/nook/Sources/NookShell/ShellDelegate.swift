import AppKit
import Combine
import NookModules
import NookUI

/// 셸 (docs/design/nook.md, #1488): 상단 바 아이콘 · 팝오버 탭 · 전역 단축키 · 모듈 설치/삭제 · 업데이트.
/// 기능은 모듈이 맡는다. 모듈과는 ModuleSignal 로만 말하고, 금고 · 화면 녹화 코드를 싣지 않는다.
final class ShellDelegate: NSObject, NSApplicationDelegate {
    private let model = ShellModel()
    private lazy var updates = UpdateFlow(model: model)
    private lazy var installer = ModuleInstaller(model: model) { [weak self] removed in
        if let removed { self?.forget(removed) }
        self?.refreshInstalled()
    }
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
    private var hotKeySettings = HotKeySettings.load()
    /// 단축키를 녹화하는 동안 팝오버의 키 입력을 받는 자리.
    private var recordMonitor: Any?
    private var signals: [AnyObject] = []
    private var modelChanges: AnyCancellable?
    private static let lastTabKey = "lastTab"
    /// 메뉴 막대에 보일 항목 (#1562).
    private static let metricsKey = "menuBarMetrics"
    private static let intervalKey = "menuBarMetricsInterval"
    /// 마지막으로 받은 값. 화면(model.sample)에는 Monitor 화면을 보는 동안만 넘긴다.
    private var sample: MetricSample?
    /// 바뀐 점을 확인한 마지막 버전 (#1552).
    private static let notesSeenKey = "notesSeen"
    /// 이 키가 있으면 바뀐 점 기록이 생기기 전 버전을 쓴 맥이다. 0.28.0 부터 켤 때마다 새 버전을 확인하며 적는다.
    private static let usedBeforeKey = "updateCheckedAt"

    func applicationDidFinishLaunching(_ notification: Notification) {
        configureStatusItem()
        configurePanel()
        observeModules()
        refreshInstalled()
        for module in model.installed {
            if !module.launchedByAgent, !module.onDemand { ModuleLauncher.standby(module) }
            ModuleSignal.report.post(module)
        }
        // 업데이트로 다시 시작했거나 아직 보지 않은 바뀐 점이 있으면 홈을 연다. 아이콘이 상단 바에 자리를 잡은 뒤에 띄운다.
        let hasNotes = loadNotes()
        if updates.resume() || hasNotes {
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
        item.button?.target = self
        item.button?.action = #selector(iconClicked)
        statusItem = item
        model.metrics = MetricSelection(saved: UserDefaults.standard.stringArray(forKey: Self.metricsKey))
        model.interval = MetricInterval(saved: UserDefaults.standard.integer(forKey: Self.intervalKey))
        ModuleLauncher.monitor.onEnd = { [weak self] in
            self?.model.statuses[Module.monitor.id] = nil
            self?.setSample(nil)
        }
        showStatusItem()
        // 동작은 뗄 때 불린다. 모듈 팝오버는 누를 때 닫히므로 누른 순간을 적어 둔다.
        iconPressMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            if let self, let window = self.statusItem?.button?.window, event.window === window { self.iconPressedAt = event.timestamp }
            return event
        }
    }

    /// 표식 오른쪽에 켠 항목의 값을 보인다 (#1562). Monitor 가 없거나 끝나면 표식만 남는다.
    private func showStatusItem() {
        let image = StatusIcon.make(sample, showing: model.metrics.ordered)
        statusItem?.button?.image = image
        statusItem?.button?.setAccessibilityLabel(image.accessibilityDescription)
    }

    private func toggleMetric(_ metric: Metric) {
        model.metrics.toggle(metric)
        UserDefaults.standard.set(model.metrics.saved, forKey: Self.metricsKey)
        showStatusItem()
        keepMonitor()
    }

    private func setInterval(_ interval: MetricInterval) {
        guard interval != model.interval else { return }
        model.interval = interval
        UserDefaults.standard.set(interval.rawValue, forKey: Self.intervalKey)
        keepMonitor()
    }

    /// 보일 값이 있는 동안만 Monitor 를 띄운다 (#1562). 시작 · 항목과 주기 바꾸기 · 팝오버 열고 닫기 · 설치 뒤에 부른다.
    /// 스스로 끝난 Monitor 도 다음에 부를 때 다시 뜬다. 설치 · 삭제하는 중에는 띄우지 않는다.
    private func keepMonitor() {
        let needed = model.installed.contains(.monitor) && model.job == nil && model.metrics.needsMeasuring(pageOpen: monitorPageOpen)
        let arguments = MonitorArguments(interval: model.interval, shell: ProcessInfo.processInfo.processIdentifier)
        ModuleLauncher.monitor.keep(needed ? arguments.list : nil)
    }

    private var monitorPageOpen: Bool { toggle.owner == .shell && model.tab == .module(.monitor) }

    private func setSample(_ sample: MetricSample?) {
        func texts() -> [String?] { model.metrics.ordered.map { self.sample?.text($0) } }
        let before = texts()
        self.sample = sample
        // 닫힌 팝오버도 값이 바뀌면 화면 전체를 다시 계산해, 메뉴 막대를 그리는 것만큼 CPU 를 쓴다(실측, docs/design/monitor.md).
        if monitorPageOpen { model.sample = sample }
        if texts() != before { showStatusItem() }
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
            settings: { [weak self] in
                self?.closePanel()
                self?.deliver(.settings, to: $0)
            },
            install: { [weak self] in self?.installer.submit(.install, $0) },
            remove: { [weak self] in
                self?.model.confirming = nil
                self?.installer.submit(.remove, $0)
            },
            uninstall: { [weak self] in
                self?.model.confirmingUninstall = false
                self?.installer.submit(.uninstall)
            },
            update: { [weak self] in self?.updates.start() },
            checkUpdate: { [weak self] in self?.updates.ask() },
            quit: { NSApp.terminate(nil) },
            recordHotKey: { [weak self] in self?.beginRecording($0) },
            cancelRecording: { [weak self] in self?.endRecording() },
            resetHotKey: { [weak self] in self?.resetHotKey($0) },
            toggleMetric: { [weak self] in self?.toggleMetric($0) },
            setInterval: { [weak self] in self?.setInterval($0) },
            confirmNotes: { [weak self] in self?.confirmNotes() },
            openChangelog: { NSWorkspace.shared.open(ReleaseNotes.changelogURL) }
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
        model.sample = sample
        model.confirming = nil
        model.confirmingUninstall = false
        updates.check()
        switch tab {
        case .home: model.installed.forEach { ModuleSignal.report.post($0) }
        case .module(let module): ModuleSignal.report.post(module)
        }
        showPanel(below: anchor)
        keepMonitor()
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
        endRecording()
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
        if let monitor = outsideClickMonitor {
            NSEvent.removeMonitor(monitor)
            outsideClickMonitor = nil
        }
        toggle.closed(.shell, at: ProcessInfo.processInfo.systemUptime)
        keepMonitor()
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

    // MARK: 바뀐 점

    /// 앱에 넣은 변경 기록에서 지금 버전의 절을 읽어, 띄울 차례면 홈에 올린다. 띄우면 true 다.
    private func loadNotes() -> Bool {
        let defaults = UserDefaults.standard
        guard let current = AppUpdater.installedVersion else { return false }
        let decision = ReleaseNotesGate.decide(seen: defaults.string(forKey: Self.notesSeenKey), current: current,
                                               usedBefore: defaults.object(forKey: Self.usedBeforeKey) != nil)
        switch decision {
        case .none:
            return false
        case .markSeen:
            defaults.set(current, forKey: Self.notesSeenKey)
            return false
        case .show:
            guard let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
                  let changelog = try? String(contentsOf: url, encoding: .utf8),
                  let notes = ReleaseNotes.parse(changelog, version: current) else {
                defaults.set(current, forKey: Self.notesSeenKey)
                return false
            }
            model.notes = notes
            return true
        }
    }

    private func confirmNotes() {
        if let notes = model.notes { UserDefaults.standard.set(notes.version, forKey: Self.notesSeenKey) }
        model.notes = nil
    }

    // MARK: 모듈

    /// 설치 자리를 새로 읽고 탭 · 단축키를 맞춘다.
    private func refreshInstalled() {
        defer { keepMonitor() }
        let installed = InstalledModules().all
        guard installed != model.installed else { return }
        model.installed = installed
        if case .module(let module) = model.tab, !installed.contains(module) { model.tab = .home }
        let ids = Set(installed.map(\.id))
        model.statuses = model.statuses.filter { ids.contains($0.key) }
        if !installed.contains(.monitor) { setSample(nil) }
        hotKeys = hotKeys.filter { ids.contains($0.key) }
        for module in installed where hotKeys[module.id] == nil && model.recording != module {
            registerHotKey(module)
        }
        showHotKeys()
    }

    /// 삭제한 앱의 설정은 삭제 작업이 파일에서 지웠다(modules.sh forget_in_shell, #1565). 켜져 있는 동안 들고 있던 값도 맞춘다.
    private func forget(_ module: Module) {
        hotKeySettings = .load()
        guard module == .monitor else { return }
        model.metrics = MetricSelection()
        model.interval = .standard
    }

    private func registerHotKey(_ module: Module) {
        guard let key = hotKeySettings.hotKey(for: module) else { return }
        let (hotKey, status) = makeHotKey(key, for: module)
        ShellLog.result("hotkey-register", module, code: ShellLog.Code(status: status))
        hotKeys[module.id] = hotKey
    }

    /// 단축키를 만들고 등록하는 자리는 여기 하나다. 키는 모듈 목록 또는 사람이 바꾼 설정(HotKeySettings)에서만 온다.
    private func makeHotKey(_ hotKey: HotKey, for module: Module) -> (GlobalHotKey, OSStatus) {
        let made = GlobalHotKey(hotKey)
        let status = made.register { [weak self] in self?.start(module) }
        return (made, status)
    }

    private func showHotKeys() {
        model.hotKeyLabels = Dictionary(uniqueKeysWithValues: Module.all.compactMap { module in
            hotKeySettings.hotKey(for: module).map { (module.id, $0.label) }
        })
        model.customHotKeys = Set(Module.all.filter(hotKeySettings.isCustom).map(\.id))
    }

    // MARK: 단축키 바꾸기 (#1552)

    /// 「바꾸기」: 팝오버가 다음에 받는 키 조합을 그 모듈의 단축키로 쓴다. 녹화하는 동안 지금 단축키를 풀어 두어,
    /// 같은 키를 다시 눌러도 캡처가 시작되지 않는다.
    private func beginRecording(_ module: Module) {
        endRecording()
        hotKeys[module.id] = nil
        model.recording = module
        model.hotKeyNotice = nil
        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.recorded(event, for: module)
            return nil
        }
    }

    private func recorded(_ event: NSEvent, for module: Module) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let modifiers = flags.intersection([.control, .option, .shift, .command])
        if event.keyCode == 0x35, modifiers.isEmpty {   // Esc
            endRecording()
            return
        }
        guard let name = HotKeyNames.name(keyCode: Int(event.keyCode), characters: event.charactersIgnoringModifiers) else {
            model.hotKeyNotice = ModuleFailure(module: module, text: "이 키는 단축키로 쓸 수 없습니다. 다른 키를 누르세요")
            return
        }
        let hotKey = HotKey(keyCode: Int(event.keyCode), control: modifiers.contains(.control), option: modifiers.contains(.option),
                            shift: modifiers.contains(.shift), command: modifiers.contains(.command), key: name)
        apply(hotKey, to: module)
    }

    /// 판정 → 등록 → 저장 순서다. 어느 단계에서 막히면 이전 단축키가 그대로이고 녹화를 이어 간다.
    private func apply(_ hotKey: HotKey, to module: Module) {
        if let rejection = hotKeySettings.rejection(hotKey, for: module) {
            model.hotKeyNotice = ModuleFailure(module: module, text: rejection.text)
            return
        }
        let (candidate, status) = makeHotKey(hotKey, for: module)
        ShellLog.result("hotkey-change", module, code: ShellLog.Code(status: status))
        guard status == noErr else {
            model.hotKeyNotice = ModuleFailure(module: module, text: "\(hotKey.label) 는 등록되지 않았습니다(다른 앱이 쓰는 중일 수 있습니다). 다른 키를 누르세요")
            return
        }
        var next = hotKeySettings
        next.set(hotKey, for: module)
        do {
            try next.save()
        } catch {
            ShellLog.result("hotkey-save", module, code: "failed")
            model.hotKeyNotice = ModuleFailure(module: module, text: "단축키를 저장하지 못했습니다. 이전 단축키를 그대로 씁니다")
            endRecording()
            return
        }
        hotKeySettings = next
        hotKeys[module.id] = candidate
        endRecording()
    }

    /// 녹화를 끝낸다. 새 단축키를 등록하지 않았으면 이전 단축키를 다시 등록한다.
    private func endRecording() {
        if let monitor = recordMonitor {
            NSEvent.removeMonitor(monitor)
            recordMonitor = nil
        }
        guard let module = model.recording else { return }
        model.recording = nil
        if hotKeys[module.id] == nil, model.installed.contains(module) { registerHotKey(module) }
        showHotKeys()
    }

    /// 「기본값으로」: 기본 단축키도 바꾸기와 같은 판정 → 등록 → 저장 순서다 (#1552). 다른 모듈이 그 기본 키를 이미 쓰거나
    /// 다른 앱이 써서 등록되지 않으면 지금 단축키를 그대로 두고 안내한다. 저장 때 기본값과 같은 키는 바꾼 것으로 남지 않는다(set).
    private func resetHotKey(_ module: Module) {
        endRecording()
        if let hotKey = module.hotKey { apply(hotKey, to: module) }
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
        model.failure = ModuleFailure(module: module, text: "띄우지 못했습니다. 「다시 설치」를 누르세요")
        open(.home)
    }

    private func observeModules() {
        for module in Module.all {
            signals.append(ModuleSignal.status.observe(module) { [weak self] in
                if module.onDemand { ModuleLauncher.monitorReported($0) }
                self?.received(ModuleStatus($0), from: module)
            })
            signals.append(ModuleSignal.panelClosed.observe(module) { [weak self] _ in
                self?.toggle.closed(.module(module), at: ProcessInfo.processInfo.systemUptime)
            })
            signals.append(ModuleSignal.selectTab.observe(module) { [weak self] in self?.moduleSelected(PanelTab($0), from: module) })
        }
        signals.append(ModuleSignal.metrics.observe(.monitor) { [weak self] in
            guard let self, self.model.installed.contains(.monitor) else { return }
            self.setSample(MetricSample($0))
        })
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
