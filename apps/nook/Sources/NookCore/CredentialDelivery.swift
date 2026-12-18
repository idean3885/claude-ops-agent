import Foundation

// 자격 증명 전달 포트 (ADR-0053 「도메인」 자격 증명 전달 포트 · 어댑터, 「컴포넌트 다이어그램」, #1485).
// 판정 · 조립(AgentService · 단축키 입력)은 이 파일의 포트에만 의존하고 개별 어댑터를 알지 않는다.
// 대상 종류가 늘면 CredentialAdapter 를 구현한 어댑터를 등록할 뿐 포트와 판정 · 조립은 그대로다.

/// 어댑터가 판정한 동작의 종류. 위임은 이 판정으로 대조한다.
public enum Access: String, Codable, Equatable {
    case read
    case write
}

/// 「항목 · 동작 · 인자」 요청 하나. proposedAuthScheme 은 인증 방식이 없는 항목의 첫 요청에 에이전트가 함께 넘긴 제안이다.
public struct DeliveryRequest: Equatable {
    public let item: VaultItem
    public let adapter: AdapterKind
    public let action: String
    public let arguments: [String]
    public let proposedAuthScheme: AuthScheme?

    public init(item: VaultItem, adapter: AdapterKind, action: String, arguments: [String] = [],
                proposedAuthScheme: AuthScheme? = nil) {
        self.item = item
        self.adapter = adapter
        self.action = action
        self.arguments = arguments
        self.proposedAuthScheme = proposedAuthScheme
    }

    /// 전달에 쓸 인증 방식: 항목에 저장된 것, 없으면 제안.
    public var authScheme: AuthScheme? { item.authScheme ?? proposedAuthScheme }
}

/// 어댑터가 대상에 건넬 때 쓰는 것. 값은 fields 에만 있다. body 는 값이 아니라 에이전트가 준 요청 본문 그대로다.
public struct DeliveryContext {
    public let fields: [ResolvedField]
    public let body: Data?
    public let workingDirectory: String
    /// 터널을 열었으면 그 로컬 포트. 어댑터는 대상 대신 이 주소(127.0.0.1)로만 보낸다.
    public let tunnelPort: Int?

    public init(fields: [ResolvedField], body: Data? = nil, workingDirectory: String = "/", tunnelPort: Int? = nil) {
        self.fields = fields
        self.body = body
        self.workingDirectory = workingDirectory
        self.tunnelPort = tunnelPort
    }

    func with(tunnelPort: Int) -> DeliveryContext {
        DeliveryContext(fields: fields, body: body, workingDirectory: workingDirectory, tunnelPort: tunnelPort)
    }

    /// 출력에서 가릴 값의 바이트. 텍스트는 UTF-8, 파일 키는 내용 그대로다.
    public var secrets: [Data] {
        fields.map { $0.fileContents ?? Data($0.value.utf8) }
    }

    /// 그 용도의 필드 하나. 없으면 nil, 둘 이상이면 어느 값인지 정해지지 않아 실패한다.
    public func field(_ purpose: Purpose) throws -> ResolvedField? {
        let matches = fields.filter { $0.purpose == purpose }
        guard matches.count <= 1 else { throw AdapterRejection.ambiguousField(purpose) }
        return matches.first
    }
}

/// 전달 결과. 종료 코드는 에이전트에 그대로 돌려준다.
public struct DeliveryOutcome: Equatable {
    public let exitCode: Int32
    /// 대상이 요청을 받아들였다(API 통신: curl 0 이고 HTTP 2xx). 제안한 인증 방식을 저장할지 묻는 조건이다.
    public let accepted: Bool
    /// 사람만 할 수 있는 사전 조건 실패의 사유(가린 출력의 첫 줄). nil 이면 해당 없음.
    public let precondition: String?

    public init(exitCode: Int32, accepted: Bool = false, precondition: String? = nil) {
        self.exitCode = exitCode
        self.accepted = accepted
        self.precondition = precondition
    }

    /// 등록한 프로그램이 「사람만 할 수 있는 사전 조건 실패」를 알리는 종료 코드 (sysexits EX_TEMPFAIL).
    public static let preconditionExitCode: Int32 = 75
}

/// 포트 · 어댑터가 요청을 받지 않는 사유. 값은 담지 않는다(용도 · 어댑터 이름만).
public enum AdapterRejection: Error, Equatable {
    /// 등록표에 없거나 실행할 어댑터가 없다.
    case unknownAdapter(AdapterKind)
    /// 고정한 실행 파일이 바뀌었다. 사람이 Touch ID 로 다시 확인하기 전까지 실행하지 않는다.
    case needsReconfirmation(AdapterKind)
    /// 그 어댑터가 모르는 동작이다.
    case unsupportedAction(String)
    /// 인자가 그 동작의 형식과 다르다. 사유에는 형식만 적는다.
    case badArguments(String)
    /// 인증 방식이 없고 제안도 없다.
    case missingAuthScheme
    /// 그 용도의 필드가 없다.
    case missingField(Purpose)
    /// 그 용도의 필드가 둘 이상이라 어느 값인지 정해지지 않는다.
    case ambiguousField(Purpose)
    /// 값에 줄바꿈 · 따옴표 밖 글자가 있어 설정에 안전하게 넣을 수 없다.
    case unsafeValue(Purpose)
    /// 요청이 대상(기본 주소 · 터널이 연 주소) 밖으로 나간다.
    case outsideTarget
    /// 터널을 열 수 없는 어댑터이거나 터널이 열리지 않았다.
    case tunnelFailed
    /// 토큰 발급(ADR-0059 결정 3)이 2xx 가 아니거나 응답에서 토큰을 꺼내지 못했다. 사유에는 HTTP 상태 · 종료 코드만 적고 값 · 응답 본문은 싣지 않는다.
    case tokenIssueFailed(String)
    /// 실행하지 못했다.
    case launchFailed
}

/// 어댑터 (ADR-0053 「도메인」 어댑터). 동작의 읽기 · 쓰기를 판정하고, 용도별 값으로 대상에 건넨다.
public protocol CredentialAdapter: AnyObject {
    var kind: AdapterKind { get }
    /// 동작이 읽기인지 쓰기인지. 모르는 동작 · 형식이 틀린 인자 · 인증 방식 없음은 여기서 거부한다(사람에게 묻기 전).
    func access(of request: DeliveryRequest) throws -> Access
    /// 대상에 건넨다. 출력은 값을 가려 넘기고, 끝나면 completion 을 한 번 부른다. 손잡이로 끝낼 수 있다.
    /// 시작하기 전에 알 수 있는 거부는 던지고, 시작한 뒤에야 알 수 있는 거부(토큰 발급 실패 등)는 completion 의 실패로 알린다.
    func deliver(_ request: DeliveryRequest, context: DeliveryContext, output: @escaping (AgentOutputStream, Data) -> Void,
                 completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) throws -> CommandHandle
}

/// 터널을 여는 어댑터 (docs/design/secrets.md 「흐름」 에이전트 요청: 터널 너머 API). 연 동안 127.0.0.1 의 로컬 포트가 원격 대상으로 이어진다.
public protocol TunnelProviding: AnyObject {
    func openTunnel(fields: [ResolvedField], remoteHost: String, remotePort: Int, workingDirectory: String) throws -> OpenTunnel
}

/// 열린 터널. close 는 여러 번 불러도 한 번만 닫는다.
public final class OpenTunnel {
    public let localPort: Int
    private let closer: () -> Void
    private let lock = NSLock()
    private var closed = false

    public init(localPort: Int, close: @escaping () -> Void) {
        self.localPort = localPort
        closer = close
    }

    public func close() {
        lock.lock()
        let first = !closed
        closed = true
        lock.unlock()
        if first { closer() }
    }
}

/// 포트가 어댑터를 찾고 실행 파일 고정을 확인한 뒤 어댑터가 판정한 결과. deliver 에 그대로 넘긴다.
public struct DeliveryPlan {
    public let request: DeliveryRequest
    public let access: Access
    public let registration: AdapterRegistration
}

/// 터널 너머 요청이면 터널을 여는 항목의 계획과 값.
public struct TunnelRoute {
    public let plan: DeliveryPlan
    public let fields: [ResolvedField]
    public let remoteHost: String
    public let remotePort: Int

    public init(plan: DeliveryPlan, fields: [ResolvedField], remoteHost: String, remotePort: Int) {
        self.plan = plan
        self.fields = fields
        self.remoteHost = remoteHost
        self.remotePort = remotePort
    }
}

/// 자격 증명 전달 포트 (driven 포트). 판정 · 조립은 이 프로토콜에만 의존한다.
public protocol CredentialDeliveryPort: AnyObject {
    /// 등록표에서 어댑터를 찾고, 고정한 실행 파일이 지금 파일과 같은지 보고, 어댑터에 읽기 · 쓰기 판정을 받는다.
    func plan(_ request: DeliveryRequest, registry: [AdapterRegistration]) throws -> DeliveryPlan
    /// 실행 직전에 실행 파일을 다시 확인하고 어댑터로 건넨다. 터널이 있으면 먼저 열고 끝나면 닫는다.
    /// 거부 · 실패는 completion 의 실패로 한 번 알린다. 실행 중이면 손잡이를 돌려준다.
    @discardableResult
    func deliver(_ plan: DeliveryPlan, context: DeliveryContext, tunnel: TunnelRoute?,
                 output: @escaping (AgentOutputStream, Data) -> Void,
                 completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) -> CommandHandle?
}

/// 등록표와 주입한 어댑터로 요청을 처리하는 포트. 사람이 등록한 프로그램은 등록표의 고정값으로 어댑터를 만든다.
public final class AdapterPort: CredentialDeliveryPort {
    private let adapters: [CredentialAdapter]
    private let programAdapter: (AdapterRegistration) -> CredentialAdapter?
    private let verifier: ExecutableVerifying
    private let schedule: (@escaping () -> Void) -> Void

    /// adapters: 앱에 든 어댑터(타이핑 · SSH · API 통신)와 테스트의 가짜. programAdapter: 등록한 프로그램의 어댑터를 만든다.
    /// schedule: 터널을 열고 기다리는 일을 돌릴 자리. 기본은 백그라운드 큐이고, 테스트는 바로 부른다.
    public init(adapters: [CredentialAdapter], programAdapter: @escaping (AdapterRegistration) -> CredentialAdapter? = { _ in nil },
                verifier: ExecutableVerifying,
                schedule: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.global(qos: .userInitiated).async(execute: $0) }) {
        self.adapters = adapters
        self.programAdapter = programAdapter
        self.verifier = verifier
        self.schedule = schedule
    }

    public func plan(_ request: DeliveryRequest, registry: [AdapterRegistration]) throws -> DeliveryPlan {
        guard let registration = registry.first(where: { $0.kind == request.adapter }) else {
            throw AdapterRejection.unknownAdapter(request.adapter)
        }
        let adapter = try self.adapter(for: registration)
        try registration.verify(with: verifier)
        return DeliveryPlan(request: request, access: try adapter.access(of: request), registration: registration)
    }

    @discardableResult
    public func deliver(_ plan: DeliveryPlan, context: DeliveryContext, tunnel: TunnelRoute?,
                        output: @escaping (AgentOutputStream, Data) -> Void,
                        completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) -> CommandHandle? {
        let adapter: CredentialAdapter
        do {
            adapter = try self.adapter(for: plan.registration)
            // 실행 직전에 다시 본다. 계획한 뒤 지문을 기다리는 사이 파일이 바뀔 수 있다.
            try plan.registration.verify(with: verifier)
        } catch {
            completion(.failure(Self.rejection(error)))
            return nil
        }
        guard let tunnel else {
            return start(adapter, plan, context, output, completion)
        }
        let handle = DeferredHandle()
        schedule { [self] in
            let opened: OpenTunnel
            do {
                guard !handle.isTerminated else { return completion(.failure(.launchFailed)) }
                let provider = try self.adapter(for: tunnel.plan.registration) as? TunnelProviding
                try tunnel.plan.registration.verify(with: verifier)
                guard let provider else { return completion(.failure(.tunnelFailed)) }
                opened = try provider.openTunnel(fields: tunnel.fields, remoteHost: tunnel.remoteHost, remotePort: tunnel.remotePort,
                                                 workingDirectory: context.workingDirectory)
            } catch {
                return completion(.failure(Self.rejection(error, otherwise: .tunnelFailed)))
            }
            let inner = start(adapter, plan, context.with(tunnelPort: opened.localPort), output) { result in
                opened.close()
                completion(result)
            }
            if inner == nil { opened.close() }
            handle.attach(inner, onTerminate: opened.close)
        }
        return handle
    }

    private func start(_ adapter: CredentialAdapter, _ plan: DeliveryPlan, _ context: DeliveryContext,
                       _ output: @escaping (AgentOutputStream, Data) -> Void,
                       _ completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) -> CommandHandle? {
        do {
            return try adapter.deliver(plan.request, context: context, output: output, completion: completion)
        } catch {
            completion(.failure(Self.rejection(error)))
            return nil
        }
    }

    private func adapter(for registration: AdapterRegistration) throws -> CredentialAdapter {
        if let adapter = adapters.first(where: { $0.kind == registration.kind }) { return adapter }
        if case .sha256 = registration.pin, let adapter = programAdapter(registration) { return adapter }
        throw AdapterRejection.unknownAdapter(registration.kind)
    }

    static func rejection(_ error: Error, otherwise: AdapterRejection = .launchFailed) -> AdapterRejection {
        (error as? AdapterRejection) ?? otherwise
    }
}

/// 터널을 여는 동안 아직 어댑터의 손잡이가 없다. 그 사이 끝내라고 하면 열고 나서 바로 끝낸다.
private final class DeferredHandle: CommandHandle {
    private let lock = NSLock()
    private var inner: CommandHandle?
    private var onTerminate: (() -> Void)?
    private var terminated = false

    var isTerminated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    func attach(_ handle: CommandHandle?, onTerminate: @escaping () -> Void) {
        lock.lock()
        inner = handle
        self.onTerminate = onTerminate
        let already = terminated
        lock.unlock()
        if already {
            handle?.terminate()
            onTerminate()
        }
    }

    func terminate() {
        lock.lock()
        terminated = true
        let handle = inner
        let close = onTerminate
        lock.unlock()
        handle?.terminate()
        close?()
    }
}
