import AppKit
import NookCore
import NookModules

/// 단축키 입력 (docs/design/secrets.md 「흐름」 단축키 입력, #1507). 단축키를 누를 때 앞 앱을 기억하고, 관리 윈도우 항목 줄의 「입력」을 누르면
/// Nook 윈도우를 내린 뒤 기억한 앱이 그대로 앞일 때만 입력 순서대로 타이핑한다. 키보드로 고르는 입력 전용 목록은 없다.
/// 타이핑은 자격 증명 전달 포트로 타이핑 어댑터에 요청한다(ADR-0053 「컴포넌트 다이어그램」 단축키 입력 → 판정 · 조립 → 포트, #1485).
final class TypingController {
    private let vault: VaultFile
    private let port: CredentialDeliveryPort
    /// 단축키를 누를 때 앞에 있던 앱. 아이콘 · Finder 로 관리 윈도우를 열면 지운다.
    private var target: NSRunningApplication?
    /// 입력하지 않았을 때 알린다. 앱이 관리 윈도우를 다시 띄우고 사유를 보인다.
    var onRefused: ((InputDecision) -> Void)?
    /// 입력을 마쳤을 때 부른다. 진입 목적(비밀을 입력란에 넣기)을 이뤘으니 앱이 윈도우를 닫는다 (#1507 유저 플로우 1).
    var onTyped: (() -> Void)?

    init(vault: VaultFile, port: CredentialDeliveryPort) {
        self.vault = vault
        self.port = port
    }

    var hasTarget: Bool { target != nil }

    /// 단축키: 앞 앱을 기억한다(판정은 InputTarget).
    func rememberFrontApp() {
        let front = NSWorkspace.shared.frontmostApplication
        switch InputTarget.decide(front: front.map(Self.identity), own: Self.identity(NSRunningApplication.current),
                                  shellBundleID: NookPaths.shellBundleID) {
        case .remember: target = front
        case .keep: break
        case .forget: target = nil
        }
    }

    func forget() {
        target = nil
    }

    /// 「입력」. 금고를 먼저 읽어(잠겼으면 Touch ID 확인이 이 앱 앞에서 뜬다) 요청을 만든 뒤 Nook 윈도우를 내린다.
    /// 사람이 고른 입력이라 위임은 보지 않는다. 포트가 등록표 · 실행 파일 고정을 보고 타이핑 어댑터로 넘긴다.
    func type(_ itemID: UUID) {
        guard let target else {
            onRefused?(.noTarget)
            return
        }
        guard let prepared = prepare(itemID) else { return }
        NSApp.hide(nil)
        target.activate(options: [])
        waitUntilFront(target, prepared, attemptsLeft: Self.frontWaitAttempts)
    }

    private struct Prepared {
        let plan: DeliveryPlan
        let fields: [ResolvedField]
        let host: HostName?
    }

    private func prepare(_ itemID: UUID) -> Prepared? {
        do {
            let contents = try vault.load()
            guard let item = contents.item(id: itemID), InputButton.of(item, hasTarget: true) == .enabled else {
                AppLog.result("type", host: nil, code: "not-found")
                return nil
            }
            let host = item.destination.webHost
            do {
                let plan = try port.plan(DeliveryRequest(item: item, adapter: .typing, action: "type", arguments: []),
                                         registry: contents.adapterRegistry)
                // 타이핑하지 않는 필드의 값이 없어도 막지 않는다. 타이핑할 필드가 없으면 어댑터가 거부한다.
                return Prepared(plan: plan, fields: item.fields.compactMap { try? contents.resolved($0) }, host: host)
            } catch let rejection as AdapterRejection {
                AppLog.result("type", host: host, code: Self.logCode(rejection))
                return nil
            }
        } catch {
            AppLog.result("type", host: nil, code: LogCode(error: error))
            return nil
        }
    }

    /// 기억한 앱이 다시 앞에 오기를 짧게 기다린 뒤 대조한다. 끝내 다르면 아무것도 입력하지 않고 알린다.
    private func waitUntilFront(_ target: NSRunningApplication, _ prepared: Prepared, attemptsLeft: Int) {
        let current = NSWorkspace.shared.frontmostApplication
        if current?.processIdentifier != target.processIdentifier, attemptsLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.frontWaitInterval) {
                self.waitUntilFront(target, prepared, attemptsLeft: attemptsLeft - 1)
            }
            return
        }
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

    private static let frontWaitAttempts = 20
    private static let frontWaitInterval: TimeInterval = 0.05
}
