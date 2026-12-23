import AppKit
import NookCore
import NookModules

/// 단축키 입력 (docs/design/secrets.md 「흐름」 단축키 입력, #1507). 바로 전에 쓰던 앱을 늘 기억하고, 금고 윈도우 항목 줄의 「입력」을 누르면
/// Nook 윈도우를 내린 뒤 기억한 앱이 그대로 앞일 때만 입력 순서대로 타이핑한다. 키보드로 고르는 입력 전용 목록은 없다.
/// 타이핑은 자격 증명 전달 포트로 타이핑 어댑터에 요청한다(ADR-0053 「컴포넌트 다이어그램」 단축키 입력 → 판정 · 조립 → 포트, #1485).
final class TypingController {
    private let vault: VaultFile
    private let port: CredentialDeliveryPort
    /// 바로 전에 쓰던 앱. 앱이 앞으로 올 때마다 바뀌고 Nook 이 앞으로 오면 그대로다. 단축키 · 탭 · Finder 중 어디로 열었는지 구분하지 않는다.
    private var target: NSRunningApplication?
    private var activations: NSObjectProtocol?
    /// 브라우저에 입력란 정보를 요청해 둔 상태 (#1575). 금고 윈도우가 열려 있는 동안만 켠다.
    private let formRequest = WebFormRequest()
    private var isVaultOpen = false
    private static let nookBundleIDs = Set(Module.all.map(\.bundleID) + [NookPaths.shellBundleID])
    /// 입력하지 않았을 때 알린다. 앱이 금고 윈도우를 다시 띄우고 사유를 보인다.
    var onRefused: ((InputDecision) -> Void)?
    /// 입력을 마쳤을 때 부른다. 진입 목적(비밀을 입력란에 넣기)을 이뤘으니 앱이 윈도우를 닫는다 (#1507 유저 플로우 1).
    var onTyped: (() -> Void)?

    init(vault: VaultFile, port: CredentialDeliveryPort) {
        self.vault = vault
        self.port = port
        rememberFrontApp()
        activations = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            // Touch ID 확인 · Dock 처럼 잠깐 앞에 왔다 가는 시스템 프로그램은 사람이 쓰던 앱이 아니다.
            guard app?.activationPolicy == .regular else { return }
            self?.remember(app)
        }
    }

    deinit {
        if let activations { NSWorkspace.shared.notificationCenter.removeObserver(activations) }
    }

    /// 단축키: 지금 앞 앱을 기억한다. Dock 에 없는 앱(다른 상단 바 앱)의 입력란도 여기서 잡힌다.
    func rememberFrontApp() {
        remember(NSWorkspace.shared.frontmostApplication)
    }

    private func remember(_ app: NSRunningApplication?) {
        guard InputTarget.remembers(app.map(Self.identity), own: Self.identity(NSRunningApplication.current),
                                    nookBundleIDs: Self.nookBundleIDs) else { return }
        target = app
        if isVaultOpen { requestForm() }
    }

    /// 금고 윈도우를 열었다. 브라우저가 입력란 정보를 내는 데 2초쯤 걸려, 「입력」을 누르기 전에 미리 요청한다.
    func vaultDidOpen() {
        isVaultOpen = true
        requestForm()
    }

    /// 금고 윈도우를 닫았다. 방금 넣은 값을 브라우저가 처리할 시간을 두고 요청을 끈다.
    func vaultDidClose() {
        isVaultOpen = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, !self.isVaultOpen else { return }
            self.formRequest.turnOff()
        }
    }

    private func requestForm() {
        guard let target, !target.isTerminated else { return }
        formRequest.turnOn(for: target)
    }

    /// 「입력」. 금고를 먼저 읽어(잠겼으면 Touch ID 확인이 이 앱 앞에서 뜬다) 요청을 만든 뒤 Nook 윈도우를 내린다.
    /// 사람이 고른 입력이라 위임은 보지 않는다. 포트가 등록표 · 실행 파일 고정을 보고 타이핑 어댑터로 넘긴다.
    func type(_ itemID: UUID) {
        guard let target, !target.isTerminated else {
            onRefused?(.noTarget)
            return
        }
        guard let prepared = prepare(itemID) else { return }
        NSApp.hide(nil)
        target.activate(options: [])
        waitUntilReady(target, prepared, FrontSettle(target: target.processIdentifier, now: ProcessInfo.processInfo.systemUptime))
    }

    private struct Prepared {
        let plan: DeliveryPlan
        let fields: [ResolvedField]
        let host: HostName?
        /// 웹 로그인 화면에 한 번에 넣을 수 있는 항목 (#1575).
        let fillsForm: Bool
    }

    private func prepare(_ itemID: UUID) -> Prepared? {
        do {
            let contents = try vault.load()
            guard let item = contents.item(id: itemID), InputButton.of(item) == .enabled else {
                AppLog.result("type", host: nil, code: "not-found")
                return nil
            }
            let host = item.destination.webHost
            do {
                let plan = try port.plan(DeliveryRequest(item: item, adapter: .typing, action: "type", arguments: []),
                                         registry: contents.adapterRegistry)
                // 타이핑하지 않는 필드의 값이 없어도 막지 않는다. 타이핑할 필드가 없으면 어댑터가 거부한다.
                return Prepared(plan: plan, fields: item.fields.compactMap { try? contents.resolved($0) }, host: host,
                                fillsForm: LoginFill.applies(to: item))
            } catch let rejection as AdapterRejection {
                AppLog.result("type", host: host, code: Self.logCode(rejection))
                return nil
            }
        } catch {
            AppLog.result("type", host: nil, code: LogCode(error: error))
            return nil
        }
    }

    /// 기억한 앱이 다시 앞에 와서 키를 받을 준비가 되기를 짧게 기다린 뒤(FrontSettle) 대조한다. 끝내 다르면 아무것도 입력하지 않고 알린다.
    private func waitUntilReady(_ target: NSRunningApplication, _ prepared: Prepared, _ settle: FrontSettle) {
        var settle = settle
        let step = settle.step(front: NSWorkspace.shared.frontmostApplication?.processIdentifier, now: ProcessInfo.processInfo.systemUptime) {
            KeyTyper.isReady(target.processIdentifier)
        }
        guard case .done = step else {
            DispatchQueue.main.asyncAfter(deadline: .now() + FrontSettle.pollInterval) {
                self.waitUntilReady(target, prepared, settle)
            }
            return
        }
        guard prepared.fillsForm, WebFormRequest.isBrowser(target) else {
            deliverNext(target, prepared)
            return
        }
        waitForForm(target, prepared, FormSettle(requestedAt: formRequest.requestedAt, now: ProcessInfo.processInfo.systemUptime))
    }

    /// 브라우저가 입력란 정보를 낼 때까지 기다린다 (FormSettle). 앞 앱이 바뀌면 그만 기다리고 대조로 넘긴다.
    private func waitForForm(_ target: NSRunningApplication, _ prepared: Prepared, _ settle: FormSettle) {
        var settle = settle
        let fields = WebForm.fields(of: target.processIdentifier) ?? []
        let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == target.processIdentifier
        let isDone = settle.isDone(now: ProcessInfo.processInfo.systemUptime, fieldCount: fields.count,
                                   hasSecure: fields.contains { $0.kind == .secure })
        guard !isFront || isDone else {
            DispatchQueue.main.asyncAfter(deadline: .now() + FormSettle.pollInterval) {
                self.waitForForm(target, prepared, settle)
            }
            return
        }
        deliverNext(target, prepared)
    }

    private func deliverNext(_ target: NSRunningApplication, _ prepared: Prepared) {
        // 준비를 묻는 동안 앞 앱이 바뀌었을 수 있다. 앞 앱 정보는 메인 런루프가 돌아야 새로 고쳐지므로 다음 차례에 다시 읽어 대조한다.
        DispatchQueue.main.async { self.deliverIfFront(target, prepared) }
    }

    private func deliverIfFront(_ target: NSRunningApplication, _ prepared: Prepared) {
        let current = NSWorkspace.shared.frontmostApplication
        let decision = InputDecision.decide(remembered: Self.identity(target), current: current.map(Self.identity),
                                            own: Self.identity(NSRunningApplication.current))
        let host = prepared.host
        guard decision == .type else {
            AppLog.result("type", host: host, code: "front-app-changed")
            onRefused?(decision)
            return
        }
        port.deliver(prepared.plan, context: DeliveryContext(fields: prepared.fields), tunnel: nil, output: { _, _ in }) { result in
            switch result {
            case .success(let outcome):
                let typed = KeyTyper.Outcome(exitCode: outcome.exitCode)
                AppLog.result("type", host: host, code: LogCode(typed))
                if outcome.exitCode == 0 { self.onTyped?() }
                if typed == .focusStuck { self.onRefused?(.focusStuck) }
            case .failure(let rejection):
                AppLog.result("type", host: host, code: Self.logCode(rejection))
            }
        }
    }

    private static func logCode(_ rejection: AdapterRejection) -> LogCode {
        if case .needsReconfirmation = rejection { return "needs-reconfirmation" }
        return "not-found"
    }

    private static func identity(_ app: NSRunningApplication) -> AppIdentity {
        AppIdentity(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
    }
}
