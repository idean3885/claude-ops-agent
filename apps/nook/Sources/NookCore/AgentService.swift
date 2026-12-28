import Foundation

/// 에이전트 요청이 금고를 여는 자리. 앱은 LockedVault(금고 파일 + 지문 잠금)를, 테스트는 가짜를 쓴다.
public protocol AgentVault: AnyObject {
    /// 지문을 묻지 않고 지금 금고가 열려 있는가.
    var isOpen: Bool { get }
    /// 열려 있으면 지문 없이 읽고, 잠겨 있으면 reason 으로 지문을 물어 연다.
    func open(reason: String) throws -> VaultContents
    /// 열려 있어도 reason 으로 지문을 묻고 읽는다. 쓰기 요청이 쓴다.
    func confirm(reason: String) throws -> VaultContents
    /// 제안한 인증 방식을 항목에 저장한다 (#1485). reason 으로 지문을 묻고, 확인되면 그 항목에만 저장한다.
    func saveAuthScheme(_ scheme: AuthScheme, itemID: UUID, reason: String) throws
}

/// 금고 파일과 지문 잠금(#1467)으로 여는 AgentVault.
public final class LockedVault: AgentVault {
    private let vault: VaultFile
    private let lock: VaultLock

    public init(vault: VaultFile, lock: VaultLock) {
        self.vault = vault
        self.lock = lock
    }

    public var isOpen: Bool {
        if case .unlocked = lock.state { return true }
        return false
    }

    public func open(reason: String) throws -> VaultContents {
        isOpen ? try vault.load() : try confirm(reason: reason)
    }

    public func confirm(reason: String) throws -> VaultContents {
        try lock.confirm(try vault.readHeader(), reason: reason)
        return try vault.load()
    }

    public func saveAuthScheme(_ scheme: AuthScheme, itemID: UUID, reason: String) throws {
        try lock.confirm(try vault.readHeader(), reason: reason)
        try vault.update { contents in
            guard var item = contents.item(id: itemID) else { throw VaultContents.ValueRejection.unknownItem }
            item.authScheme = scheme
            try contents.save(item)
        }
    }
}

/// 알림 · 최근 실행을 받는 자리. 실행 시작 · 끝 · 거부마다 부른다. 항목에는 값이 없다. 파일로 남기지 않는다(#1485).
public protocol AgentEvents: AnyObject {
    func started(_ entry: UsageEntry)
    func finished(_ entry: UsageEntry)
    func denied(_ entry: UsageEntry)
    /// 에이전트가 항목 목록을 봤다 (#1483). 값은 없고 기록만 남긴다.
    func listed(_ entry: UsageEntry)
    /// 「원본 남음」 파일 키가 쓰인 요청이 종료 코드 0 으로 끝났다 (#1479). 앱은 이때 원본 파일을 지울지 한 번에 묻는다.
    /// command 는 「어댑터 동작」이다. 값은 없고 offers 는 지우기 전 대조에 쓸 금고 값을 앱 안에서만 들고 간다.
    func fileKeysWorked(_ offers: [RemainingOriginals.Offer], command: String)
    /// 어댑터가 사람만 할 수 있는 사전 조건(네트워크 연결 등) 실패를 알렸다 (#1485). 앱은 알림을 띄우고 멈춘다. reason 은 가린 출력의 첫 줄이다.
    func preconditionFailed(_ entry: UsageEntry, reason: String)
}

/// 에이전트 요청 처리 (docs/design/secrets.md 「흐름」 에이전트 요청, #1468 · #1485). 판정 · 조립 자리다.
///
/// show · connect (#1485): 자격 증명 전달 포트에만 의존하고 개별 어댑터를 알지 않는다.
/// 에이전트 위임은 connect 하나로 어댑터를 거친다. 명령을 직접 실행하는 길은 두지 않는다(ADR-0059 결정 1).
/// connect 순서: 항목을 찾는다 → 항목이 정한 어댑터로 포트에 계획을 받는다(등록표 · 실행 파일 고정 확인 ·
/// 어댑터의 읽기 · 쓰기 판정) → 그 어댑터의 위임과 대조한다. 읽기가 꺼져 있으면 거부, 쓰기는 켜진 30분 동안만 실행마다 지문을 받는다
/// (그 지문은 승인 윈도우를 열지 않는다) → 터널 너머면 터널 항목의 위임(읽기)을 본다 → 포트로 건넨다 → 어댑터가 받아들임을 알리고
/// 제안한 인증 방식으로 부른 것이면 사람에게 저장을 묻는다 → 사전 조건 실패면 알린다.
/// 거부하면 고칠 방법을 사유에 싣는다(ADR-0059 결정 2).
/// 값을 돌려주는 경로는 없다. 응답은 종료 코드 · 거부 사유(이름만) · 가린 출력뿐이다.
public final class AgentService {
    public struct Denial: Error, Equatable {
        public enum Code: String {
            case unknownItem = "unknown-item"
            case ambiguousItem = "ambiguous-item"
            case approvalFailed = "approval-failed"
            case launchFailed = "launch-failed"
            case badRequest = "bad-request"
            /// 어댑터의 읽기 위임이 꺼져 있다 (#1483).
            case readNotDelegated = "read-not-delegated"
            /// 쓰기 요청인데 쓰기 위임이 꺼져 있거나 지났다 (#1483).
            case writeNotDelegated = "write-not-delegated"
            /// connect 를 받을 어댑터가 없는 항목이다 (#1485).
            case noAdapter = "no-adapter"
            /// 고정한 실행 파일이 바뀌어 사람이 다시 확인해야 한다 (#1485).
            case needsReconfirmation = "needs-reconfirmation"
            /// 어댑터가 모르는 동작이다 (#1485).
            case unsupportedAction = "unsupported-action"
            /// 인증 방식이 없는 API 항목을 제안 없이 불렀다 (#1485).
            case missingAuthScheme = "missing-auth-scheme"
            /// 요청이 대상 밖으로 나간다 (#1485).
            case outsideTarget = "outside-target"
            /// 터널을 열지 못했다 (#1485).
            case tunnelFailed = "tunnel-failed"
            /// 토큰 발급이 실패했다 (ADR-0059 결정 3).
            case tokenIssueFailed = "token-issue-failed"
        }

        public let code: Code
        /// 사람이 읽는 사유. 항목 이름 · 동작 · 필드 이름만 담고 값은 담지 않는다.
        public let message: String
    }

    private let vault: AgentVault
    private let events: AgentEvents
    /// 「원본 남음」 기억 (#1479). 성공한 요청 뒤 물을 원본을 고른다.
    private let originals: RemainingOriginals
    private let now: () -> Date
    /// 자격 증명 전달 포트 (#1485). connect 는 이것만 거쳐 대상에 닿는다.
    private let port: CredentialDeliveryPort
    /// 실행이 끝난 뒤 사람에게 묻는 일(인증 방식 저장)을 돌릴 자리. 앱은 메인 큐, 테스트는 바로 부른다.
    private let onMain: (@escaping () -> Void) -> Void

    public init(vault: AgentVault, port: CredentialDeliveryPort, events: AgentEvents, originals: RemainingOriginals,
                now: @escaping () -> Date = Date.init, onMain: @escaping (@escaping () -> Void) -> Void = { $0() }) {
        self.vault = vault
        self.port = port
        self.events = events
        self.originals = originals
        self.now = now
        self.onMain = onMain
    }

    /// 항목 보기 (#1485). 값 없이 필드 이름 · 용도 · 종류 · 어댑터별 위임 · 인증 방식 유무 · 터널 유무만 준다.
    /// 금고가 잠겨 있으면 금고를 여는 지문만 묻는다.
    public func show(_ reference: String) throws -> AgentShownItem {
        let contents: VaultContents
        do {
            contents = try vault.open(reason: "에이전트가 항목을 봄: \(reference)")
        } catch {
            throw Denial(code: .approvalFailed, message: "금고를 열지 못했다")
        }
        let item = try Self.find(reference, in: contents)
        let via = item.tunnel.flatMap { tunnel in contents.sortedItems.first { $0.id == tunnel.viaItemID } }
        let viaName = via.map(contents.agentReference) ?? "(없는 항목)"
        return AgentShownItem(item, reference: contents.agentReference(of: item), tunnelVia: item.tunnel == nil ? nil : viaName, now: now())
    }

    /// 항목으로 동작 요청 (#1485). 거부면 completion 에 Denial 을 주고 nil 을 돌려준다.
    @discardableResult
    public func connect(_ request: AgentConnectRequest, callerPID: Int32, output: @escaping (AgentOutputStream, Data) -> Void,
                        completion: @escaping (Result<Int32, Denial>) -> Void) -> CommandHandle? {
        var itemName = request.item
        var command = request.action
        var action: UsageEntry.Action?
        func deny(_ denial: Denial) -> CommandHandle? {
            events.denied(UsageEntry(time: now(), item: itemName, command: command, decision: .denied,
                                     reason: denial.code.rawValue, callerPID: callerPID, action: action))
            completion(.failure(denial))
            return nil
        }

        let item: VaultItem
        let plan: DeliveryPlan
        let fields: [ResolvedField]
        let tunnel: TunnelRoute?
        do {
            let contents: VaultContents
            do {
                contents = try vault.open(reason: "에이전트 요청: \(request.item) · \(request.action)")
            } catch {
                throw Denial(code: .approvalFailed, message: "금고를 열지 못했다")
            }
            item = try Self.find(request.item, in: contents)
            itemName = contents.agentReference(of: item)
            guard let adapter = item.deliveryAdapter else { throw Self.noAdapter(item, named: itemName) }
            command = "\(adapter.rawValue) \(request.action)"
            let proposal = try Self.proposal(request.authScheme, for: item, named: itemName)
            plan = try Self.planned { try port.plan(DeliveryRequest(item: item, adapter: adapter, action: request.action,
                                                                     arguments: request.arguments, proposedAuthScheme: proposal),
                                                     registry: contents.adapterRegistry) }
            action = plan.access == .write ? .write : nil
            try checkDelegated(item, named: itemName, adapter: adapter, access: plan.access)
            tunnel = try route(for: item, in: contents)
            fields = try contents.resolvedFields(of: item)
            if plan.access == .write {
                try confirm(reason: Self.writeReason(itemName, Self.commandText(command, request.arguments)))
            }
        } catch let denial as Denial {
            return deny(denial)
        } catch {
            return deny(Denial(code: .approvalFailed, message: "승인받지 못했다"))
        }

        let started = UsageEntry(time: now(), item: itemName, command: command, decision: .allowed, callerPID: callerPID, action: action)
        let interruption = Interruption()
        let context = DeliveryContext(fields: fields, body: request.body, workingDirectory: request.workingDirectory)
        var launched = true
        let handle = port.deliver(plan, context: context, tunnel: tunnel, output: output) { [self] result in
            switch result {
            case .failure(let rejection):
                launched = false
                let denial = Self.denial(rejection, item: item)
                events.denied(UsageEntry(time: now(), item: started.item, command: started.command, decision: .denied,
                                         reason: denial.code.rawValue, callerPID: callerPID, action: started.action))
                completion(.failure(denial))
            case .success(let outcome):
                events.finished(UsageEntry(time: now(), item: started.item, command: started.command, decision: .allowed,
                                           exitCode: outcome.exitCode, callerPID: callerPID, action: started.action))
                if let reason = outcome.precondition {
                    events.preconditionFailed(started, reason: reason)
                }
                if outcome.exitCode == 0, !interruption.happened {
                    let offers = originals.offers(afterRunOf: item, fields: fields)
                    if !offers.isEmpty { events.fileKeysWorked(offers, command: started.command) }
                }
                guard let proposal = plan.request.proposedAuthScheme, outcome.accepted, !interruption.happened else {
                    return completion(.success(outcome.exitCode))
                }
                onMain { [self] in
                    do {
                        try vault.saveAuthScheme(proposal, itemID: item.id, reason: Self.authSchemeReason(started.item, proposal))
                        output(.standardError, Data("nook: 인증 방식을 「\(started.item)」에 저장했다\n".utf8))
                    } catch {
                        output(.standardError, Data("nook: 인증 방식을 저장하지 않았다(사람이 확인하지 않음). 다음 요청에도 --auth-scheme 을 넘긴다\n".utf8))
                    }
                    completion(.success(outcome.exitCode))
                }
            }
        }
        guard launched, let handle else { return nil }
        events.started(started)
        return InterruptibleHandle(handle, interruption: interruption)
    }

    /// 어댑터가 없는 항목의 거부. 로그인 종류(계정 · 암호)면 API 로 쓰는 길을 싣는다(ADR-0059 결정 2).
    /// 항목 종류는 필드 용도로 정해지므로 토큰 필드의 용도를 시크릿 · 앱키로 바꾸면 API 자격 증명 항목이 된다.
    static func noAdapter(_ item: VaultItem, named name: String) -> Denial {
        let base = "「\(name)」에는 connect 를 받을 어댑터가 없다(SSH · API 자격 증명 항목이 아니다)"
        guard item.credentialKind == .login else { return Denial(code: .noAdapter, message: base) }
        return Denial(code: .noAdapter, message: base + ". " + loginToAPIHint)
    }

    static let loginToAPIHint = "로그인 항목(계정 · 암호)이다. API 로 쓰려면 사람이 편집 화면에서 토큰 필드의 용도를 시크릿(또는 앱키)으로 바꾼다. Basic 인증은 계정 + 시크릿으로 두고 인증 방식 자리에 basicPassword 를 쓴다: \(AgentCommandLine.basicExample)"

    /// 제안한 인증 방식: 항목에 이미 있으면 받지 않는다(저장된 것과 다른 자리로 값을 보내지 않게). 항목의 필드 용도로 검사한다.
    private static func proposal(_ scheme: AuthScheme?, for item: VaultItem, named name: String) throws -> AuthScheme? {
        guard let scheme else { return nil }
        guard item.authScheme == nil else {
            throw Denial(code: .badRequest, message: "「\(name)」에는 인증 방식이 이미 있다. --auth-scheme 없이 부른다")
        }
        do {
            try scheme.validate(purposes: item.fields.map(\.purpose))
        } catch {
            throw Denial(code: .badRequest, message: "제안한 인증 방식이 항목의 필드 용도와 맞지 않는다: \(error)")
        }
        return scheme
    }

    /// 포트 · 어댑터의 거부를 사유로 바꾼다.
    private static func planned(_ body: () throws -> DeliveryPlan) throws -> DeliveryPlan {
        do {
            return try body()
        } catch let rejection as AdapterRejection {
            throw denial(rejection, item: nil)
        }
    }

    /// 어댑터 판정을 항목의 그 어댑터 위임과 대조한다. 읽기가 꺼져 있으면 거부, 쓰기는 켜진 30분 동안만.
    private func checkDelegated(_ item: VaultItem, named name: String, adapter: AdapterKind, access: Access) throws {
        let delegation = item.delegation(for: adapter)
        switch access {
        case .read:
            guard delegation.read else {
                throw Denial(code: .readNotDelegated, message: "「\(name)」의 \(adapter.rawValue) 읽기 위임이 꺼져 있다. 사람이 편집 화면에서 켠다")
            }
        case .write:
            guard delegation.writeAllowed(at: now()) else {
                throw Denial(code: .writeNotDelegated, message: "「\(name)」의 \(adapter.rawValue) 쓰기 위임이 꺼져 있다. 사람이 편집 화면 「AI 위임」에서 쓰기를 체크(Touch ID)해야 한다")
            }
        }
    }

    /// 터널 너머 API: 터널 항목의 어댑터로 「tunnel」을 계획하고 그 위임(읽기)을 본다.
    private func route(for item: VaultItem, in contents: VaultContents) throws -> TunnelRoute? {
        guard let tunnel = item.tunnel else { return nil }
        guard let via = contents.sortedItems.first(where: { $0.id == tunnel.viaItemID }), let adapter = via.deliveryAdapter else {
            throw Denial(code: .unknownItem, message: "「\(contents.agentReference(of: item))」의 터널 항목이 없다")
        }
        let plan = try Self.planned { try port.plan(DeliveryRequest(item: via, adapter: adapter, action: "tunnel"),
                                                    registry: contents.adapterRegistry) }
        try checkDelegated(via, named: contents.agentReference(of: via), adapter: adapter, access: plan.access)
        return TunnelRoute(plan: plan, fields: try contents.resolvedFields(of: via), remoteHost: tunnel.remoteHost,
                           remotePort: tunnel.remotePort)
    }

    static func denial(_ rejection: AdapterRejection, item: VaultItem?) -> Denial {
        switch rejection {
        case .unknownAdapter(let kind):
            return Denial(code: .noAdapter, message: "어댑터 「\(kind.rawValue)」가 등록표에 없다")
        case .needsReconfirmation(let kind):
            return Denial(code: .needsReconfirmation, message: "어댑터 「\(kind.rawValue)」의 실행 파일이 고정값과 다르다. 다시 확인 필요: 사람이 설정에서 Touch ID 로 다시 확인한다")
        case .unsupportedAction(let action):
            return Denial(code: .unsupportedAction, message: "어댑터가 모르는 동작이다: \(action)")
        case .badArguments(let format):
            return Denial(code: .badRequest, message: "인자가 형식과 다르다: \(format)")
        case .missingAuthScheme:
            return Denial(code: .missingAuthScheme, message: "인증 방식 없음: 첫 요청에 인증 방식을 제안한다. \(AgentCommandLine.authSchemeExample)")
        case .missingField(let purpose):
            return Denial(code: .badRequest, message: "용도 「\(purpose.label)」의 필드가 없다")
        case .ambiguousField(let purpose):
            return Denial(code: .badRequest, message: "용도 「\(purpose.label)」의 필드가 둘 이상이다")
        case .unsafeValue(let purpose):
            return Denial(code: .badRequest, message: "용도 「\(purpose.label)」의 값을 요청에 안전하게 넣을 수 없다(줄바꿈 · 허용 밖 글자)")
        case .outsideTarget:
            return Denial(code: .outsideTarget, message: "요청이 대상 밖으로 나간다. 경로는 / 로 시작하는 상대 경로만 받는다")
        case .tunnelFailed:
            return Denial(code: .tunnelFailed, message: "터널을 열지 못했다")
        case .tokenIssueFailed(let detail):
            return Denial(code: .tokenIssueFailed, message: "토큰 발급 실패: \(detail)")
        case .launchFailed:
            return Denial(code: .launchFailed, message: "어댑터를 실행하지 못했다")
        }
    }

    /// 인증 방식 저장 확인의 지문 이유 문구. 기본 주소와 자리(용도 → 위치 · 이름)를 보인다. 값은 없다.
    static func authSchemeReason(_ item: String, _ scheme: AuthScheme) -> String {
        AuthSchemePrompt.reason(item: item, scheme: scheme)
    }

    /// 항목 목록 (#1483). 금고가 잠겨 있으면 금고를 여는 지문만 묻는다.
    /// 값은 싣지 않는다: AgentListedItem 에는 값을 담을 칸이 없다. 최근 실행에 남긴다.
    public func list(callerPID: Int32 = 0) throws -> [AgentListedItem] {
        let contents: VaultContents
        do {
            contents = try vault.open(reason: "에이전트가 항목 목록을 봄")
        } catch {
            events.denied(UsageEntry(time: now(), item: Self.allItems, command: "list", decision: .denied,
                                     reason: Denial.Code.approvalFailed.rawValue, callerPID: callerPID, action: .list))
            throw Denial(code: .approvalFailed, message: "금고를 열지 못했다")
        }
        let time = now()
        events.listed(UsageEntry(time: time, item: Self.allItems, command: "list", decision: .allowed,
                                 callerPID: callerPID, action: .list))
        return contents.sortedItems.map { AgentListedItem($0, reference: contents.agentReference(of: $0), now: time) }
    }

    /// 실행 기록에서 「항목 목록」의 항목 자리.
    static let allItems = "*"

    private func confirm(reason: String) throws {
        _ = try confirmAndRead(reason: reason)
    }

    private func confirmAndRead(reason: String) throws -> VaultContents {
        do {
            return try vault.confirm(reason: reason)
        } catch {
            throw Denial(code: .approvalFailed, message: "Touch ID 확인을 받지 못했다")
        }
    }

    /// 항목 찾기: 「상위/하위/이름」이나 「환경/이름」이 맞는 항목, 없으면 이름이 같은 항목이 하나뿐일 때 그 항목.
    /// 카테고리 경로와 다른 항목의 「환경/이름」이 겹치면 하나를 정하지 않고 거부한다.
    static func find(_ reference: String, in contents: VaultContents) throws -> VaultItem {
        let visible = contents.sortedItems
        let byReference = visible.filter { $0.reference == reference || contents.agentReference(of: $0) == reference }
        let candidates = byReference.isEmpty ? visible.filter { $0.name == reference } : byReference
        switch candidates.count {
        case 1:
            return candidates[0]
        case 0:
            throw Denial(code: .unknownItem, message: "항목이 없다: \(reference)")
        default:
            let names = candidates.map(contents.agentReference).joined(separator: ", ")
            throw Denial(code: .ambiguousItem, message: "같은 이름의 항목이 여럿이다: \(names). 목록에 보이는 경로로 가리킨다. 경로까지 같으면 사람이 이름이나 카테고리를 바꾼다")
        }
    }

    /// 쓰기 요청의 지문 확인 이유 문구. 항목과 동작을 보이고 앞에 쓰기를 밝힌다.
    static func writeReason(_ item: String, _ command: String) -> String {
        "에이전트 쓰기 실행 승인: \(item) · \(command)"
    }

    /// 이유 문구의 동작 글자. 너무 길면 자른다.
    static func commandText(_ executable: String, _ arguments: [String]) -> String {
        let text = ([executable] + arguments).joined(separator: " ")
        return text.count > commandTextLimit ? String(text.prefix(commandTextLimit)) + "…" : text
    }

    static let commandTextLimit = 120
}

/// 호출자 연결이 끊겨 요청을 끝냈는지. 끝낸 요청은 성공으로 보지 않는다.
private final class Interruption {
    private let lock = NSLock()
    private var flag = false

    var happened: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func mark() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}

/// 끝낼 때 중단을 먼저 적고 실행기의 손잡이로 넘긴다.
private final class InterruptibleHandle: CommandHandle {
    private let inner: CommandHandle
    private let interruption: Interruption

    init(_ inner: CommandHandle, interruption: Interruption) {
        self.inner = inner
        self.interruption = interruption
    }

    func terminate() {
        interruption.mark()
        inner.terminate()
    }
}
