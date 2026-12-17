import CryptoKit
import Foundation

/// 에이전트 경로의 통신 규약 (ADR-0053 「컨테이너 다이어그램」 nook 명령 → XPC → 앱, #1468).
/// 요청은 「항목 보기」 · 「항목으로 동작 요청」(#1485) · 「항목 목록」(#1483) · 마지막 수단 「항목으로 명령 실행」 넷뿐이고, 값을 돌려주는 요청은 없다.
public enum AgentWire {
    /// 앱이 여는 XPC 서비스 이름. install.sh 의 LaunchAgent 가 MachServices 로 등록한다.
    public static let machServiceName = "io.github.idean3885.nook.agent"

    public static func serviceInterface() -> NSXPCInterface {
        NSXPCInterface(with: NookAgentService.self)
    }

    public static func outputInterface() -> NSXPCInterface {
        NSXPCInterface(with: NookAgentOutput.self)
    }

    /// 연결 서명 요건: 앱 자신을 서명한 인증서(잎 인증서)로 서명한 호출자만 붙는다(실측 3).
    /// 인증서가 없으면(애드혹 서명) 요건을 만들 수 없어 nil 이고, 앱은 리스너를 열지 않는다.
    public static func signingRequirement(leafCertificate: Data?) -> String? {
        guard let leafCertificate, !leafCertificate.isEmpty else { return nil }
        let digest = Insecure.SHA1.hash(data: leafCertificate).map { String(format: "%02X", $0) }.joined()
        return "certificate leaf = H\"\(digest)\""
    }
}

/// 앱이 내보내는 요청. 넷뿐이다. 값을 돌려주는 요청을 더하지 않는다(ADR-0053 「결정과 근거」).
@objc public protocol NookAgentService {
    /// 마지막 수단: 항목으로 명령 실행. request 는 AgentRunRequest 의 JSON 이다.
    /// 출력은 호출자의 NookAgentOutput 으로 흘려보내고, 끝나면 종료 코드를 답한다. 거부면 사유 문구를 함께 답한다.
    func run(_ request: Data, reply: @escaping (Int32, String?) -> Void)
    /// 항목 보기 (#1485). 값 없이 이름 · 필드 이름 · 용도 · 항목 종류 · 어댑터별 위임 · 인증 방식 유무 · 터널 유무만 답한다(AgentShownItem 의 JSON).
    func show(_ item: String, reply: @escaping (Data?, String?) -> Void)
    /// 항목으로 동작 요청 (#1485). request 는 AgentConnectRequest 의 JSON 이다. 앱이 어댑터로 대상에 건네고
    /// 가린 출력을 흘려보낸 뒤 종료 코드를 답한다. 거부면 사유 문구를 함께 답한다.
    func connect(_ request: Data, reply: @escaping (Int32, String?) -> Void)
    /// 항목 목록 (#1483). 항목마다 이름 · 키 이름 · 메모 · SSH 위임 상태만 답한다(AgentListedItem 배열의 JSON).
    func list(reply: @escaping (Data?, String?) -> Void)
}

/// 명령줄 도구가 내보내는, 가린 출력을 받는 자리.
@objc public protocol NookAgentOutput {
    /// stream 은 AgentOutputStream 의 원시 값이다.
    func write(_ data: Data, stream: Int)
}

public enum AgentOutputStream: Int {
    case standardOutput = 1
    case standardError = 2
}

/// 「항목으로 명령 실행」 요청. 환경과 작업 디렉토리는 명령줄 도구의 것이다.
public struct AgentRunRequest: Codable, Equatable {
    public var item: String
    /// 명령 이름과 인자. 첫 칸이 명령이다.
    public var command: [String]
    public var environment: [String: String]
    public var workingDirectory: String
    /// nook run --write (#1483). 이전 명령줄 도구의 요청에는 없고, 없으면 조회 실행이다.
    public var write: Bool?

    public init(item: String, command: [String], environment: [String: String], workingDirectory: String,
                write: Bool? = nil) {
        self.item = item
        self.command = command
        self.environment = environment
        self.workingDirectory = workingDirectory
        self.write = write
    }

    public var isWrite: Bool { write == true }
}

/// 「항목으로 동작 요청」 (#1485). 에이전트는 항목 · 동작 · 인자만 넘긴다. 어느 어댑터인지는 항목이 정한다.
/// authScheme 은 인증 방식이 없는 항목의 첫 요청에 함께 넘기는 제안이고, body 는 값이 아닌 요청 본문(nook connect --body 의 표준 입력)이다.
public struct AgentConnectRequest: Codable, Equatable {
    public var item: String
    public var action: String
    public var arguments: [String]
    public var authScheme: AuthScheme?
    public var body: Data?
    public var workingDirectory: String

    public init(item: String, action: String, arguments: [String], authScheme: AuthScheme? = nil, body: Data? = nil,
                workingDirectory: String) {
        self.item = item
        self.action = action
        self.arguments = arguments
        self.authScheme = authScheme
        self.body = body
        self.workingDirectory = workingDirectory
    }

    /// 요청 본문의 상한. XPC 메시지 하나에 싣는다.
    public static let bodyLimit = 1 << 20
}

/// 「항목 보기」의 응답 (#1485). 값을 담을 자리가 없다.
public struct AgentShownItem: Codable, Equatable {
    public struct Field: Codable, Equatable {
        public let name: String
        public let purpose: Purpose
    }

    public struct AdapterDelegation: Codable, Equatable {
        public let adapter: String
        public let read: Bool
        public let writeMinutesLeft: Int?
    }

    public let reference: String
    /// 항목 종류(CredentialKind 의 원시 값).
    public let kind: String
    /// nook connect 가 쓸 어댑터. 없으면 connect 를 받지 않는 항목이다.
    public let adapter: String?
    public let fields: [Field]
    public let delegations: [AdapterDelegation]
    public let hasAuthScheme: Bool
    /// 터널을 여는 항목의 「환경/이름」. 터널이 없으면 nil.
    public let tunnelVia: String?

    public init(_ item: VaultItem, tunnelVia: String?, now: Date) {
        reference = item.reference
        kind = item.credentialKind.rawValue
        adapter = item.deliveryAdapter?.rawValue
        fields = item.fields.map { Field(name: $0.name, purpose: $0.purpose) }
        let kinds = (item.deliveryAdapter.map { [$0] } ?? []) + item.delegations.keys.sorted { $0.rawValue < $1.rawValue }
        var seen: Set<AdapterKind> = []
        delegations = kinds.filter { seen.insert($0).inserted }.map { kind in
            let delegation = item.delegation(for: kind)
            return AdapterDelegation(adapter: kind.rawValue, read: delegation.read, writeMinutesLeft: delegation.writeMinutesLeft(at: now))
        }
        hasAuthScheme = item.authScheme != nil
        self.tunnelVia = tunnelVia
    }
}

/// `nook show` 의 출력 (#1485).
public enum AgentShowing {
    public static func render(_ item: AgentShownItem) -> String {
        var lines = [item.reference, "  종류: \(kindLabel(item.kind)) · 어댑터: \(item.adapter ?? "없음(connect 를 받지 않는다)")"]
        for field in item.fields {
            lines.append("  필드: \(field.name)\t\(field.purpose.rawValue)(\(field.purpose.label))")
        }
        for delegation in item.delegations {
            let read = delegation.read ? "읽기 켬" : "읽기 끔"
            let write = delegation.writeMinutesLeft.map { "쓰기 켬(남은 \($0)분)" } ?? "쓰기 끔"
            lines.append("  위임 \(delegation.adapter): \(read) · \(write)")
        }
        if item.adapter == AdapterKind.api.rawValue {
            lines.append(item.hasAuthScheme ? "  인증 방식: 있음" : "  인증 방식: 없음. 첫 connect 에 --auth-scheme 으로 제안한다")
        }
        lines.append(item.tunnelVia.map { "  터널: \($0) 경유" } ?? "  터널: 없음")
        return lines.joined(separator: "\n")
    }

    static func kindLabel(_ kind: String) -> String {
        switch CredentialKind(rawValue: kind) {
        case .ssh: return "SSH 자격 증명"
        case .api: return "API 자격 증명"
        case .login: return "로그인"
        case .general, nil: return "일반"
        }
    }
}

/// 「항목 목록」의 키 한 줄. 값은 없다.
public struct AgentField: Codable, Equatable {
    public let name: String
    public let environmentName: String?
    /// 파일 키면 true. 환경 변수에는 값이 아니라 실행 동안의 임시 파일 경로가 들어간다 (#1479). 이전 앱 응답에는 없다.
    public let isFile: Bool?

    public init(name: String, environmentName: String?, isFile: Bool? = nil) {
        self.name = name
        self.environmentName = environmentName
        self.isFile = isFile
    }
}

/// 「항목 목록」의 한 항목 (#1483). 값을 담을 자리가 없다: 칸은 이름 · 종류 · 환경 변수 이름뿐이다.
/// 메모는 사람이 AI 에게 보이려고 적는 부가 정보다(등록 화면 안내: 비밀 값은 적지 않는다).
public struct AgentListedItem: Codable, Equatable {
    public let reference: String
    public let fields: [AgentField]
    public let memo: String?
    /// 파일 키 항목의 SSH 위임 상태. 파일 키가 없으면 nil.
    public let ssh: AgentListedDelegation?

    public init(reference: String, fields: [AgentField], memo: String?, ssh: AgentListedDelegation?) {
        self.reference = reference
        self.fields = fields
        self.memo = memo
        self.ssh = ssh
    }

    /// 금고 항목에서 값을 빼고 만든다. now 는 쓰기 위임의 남은 분을 잰다.
    public init(_ item: VaultItem, now: Date) {
        reference = item.reference
        fields = item.fields.map(AgentField.init)
        let memo = item.memo?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.memo = memo.isEmpty ? nil : memo
        ssh = item.hasFileKey ? AgentListedDelegation(item.delegation(for: .ssh), now: now) : nil
    }
}

/// 「항목 목록」의 SSH 위임 상태. 쓰기는 켜진 동안 남은 분만 보인다.
public struct AgentListedDelegation: Codable, Equatable {
    public let read: Bool
    public let writeMinutesLeft: Int?

    public init(read: Bool, writeMinutesLeft: Int?) {
        self.read = read
        self.writeMinutesLeft = writeMinutesLeft
    }

    public init(_ delegation: Delegation, now: Date) {
        read = delegation.read
        writeMinutesLeft = delegation.writeMinutesLeft(at: now)
    }
}

extension AgentField {
    /// 금고 칸에서 이름 · 환경 변수 이름 · 파일 키 여부만 꺼낸다.
    public init(_ field: VaultItem.Field) {
        self.init(name: field.name, environmentName: field.effectiveEnvironmentName, isFile: field.isFile ? true : nil)
    }
}

/// `nook list` 의 출력 (#1483). 항목마다 「환경/이름」 줄 아래에 키 · 메모 · SSH 위임을 들여 쓴다.
public enum AgentListing {
    public static func render(_ items: [AgentListedItem]) -> String {
        guard !items.isEmpty else { return "항목이 없다" }
        return items.map(render).joined(separator: "\n")
    }

    static func render(_ item: AgentListedItem) -> String {
        var lines = [item.reference]
        for field in item.fields {
            let name = field.environmentName ?? "(환경 변수 이름 없음)"
            let kind = field.isFile == true ? "파일 키, 인자에 {{\(name)}}" : "텍스트"
            lines.append("  필드: \(field.name)\t\(name)\t\(kind)")
        }
        if let memo = item.memo {
            let memoLines = memo.split(separator: "\n", omittingEmptySubsequences: false)
            lines.append("  메모: " + memoLines.joined(separator: "\n        "))
        }
        if let ssh = item.ssh {
            let read = ssh.read ? "읽기 켬" : "읽기 끔"
            let write = ssh.writeMinutesLeft.map { "쓰기 켬(남은 \($0)분)" } ?? "쓰기 끔"
            lines.append("  AI 위임(SSH): \(read) · \(write)")
        }
        return lines.joined(separator: "\n")
    }
}

/// 명령줄 도구 `nook` 의 인자 (#1468, #1483, #1485).
///   nook show <항목>
///   nook connect [--auth-scheme <json>] [--body] <항목> <동작> [인자...]
///   nook list
///   nook run [--write] <항목> -- <명령> [인자...]   (마지막 수단)
/// 값을 출력하는 하위 명령은 두지 않는다.
public enum AgentCommandLine: Equatable {
    case show(item: String)
    case connect(item: String, action: String, arguments: [String], authScheme: AuthScheme?, readsBody: Bool)
    case run(item: String, command: [String], write: Bool)
    case list
    case help

    public enum Failure: Error, Equatable {
        case usage
    }

    public static let usage = """
    사용법:
      nook list                                  항목마다 이름 · 필드 이름 · 메모 · AI 위임(SSH)을 보인다(값은 없다)
      nook show <항목>                           필드 이름 · 용도 · 항목 종류 · 어댑터별 위임 · 인증 방식 · 터널 유무를 보인다(값은 없다)
      nook connect <항목> <동작> [인자...]        앱이 항목의 어댑터로 대상에 자격 증명을 건네고 가린 출력을 보인다
        API 통신: nook connect <항목> GET /path       GET · HEAD 는 읽기, 그 밖의 메서드는 쓰기
        SSH:      nook connect <항목> exec -- <명령>  읽기. exec-write 는 쓰기, tunnel <로컬포트>:<호스트>:<포트> 는 읽기
        --auth-scheme <json>  인증 방식이 없는 API 항목의 첫 요청에 제안한다. 호출이 성공하면 사람이 확인해 저장한다
        --body                표준 입력을 요청 본문으로 보낸다(UTF-8 텍스트)
        쓰기는 사람이 쓰기 위임을 켠 30분 동안만, 매번 Touch ID 를 받는다
      nook run <항목> -- <명령> [인자...]         마지막 수단. 필드 값을 환경 변수로 넣어 허용 목록의 명령을 실행한다(출력의 값은 가린다)
      nook run --write <항목> -- <명령> ...       마지막 수단의 쓰기 실행. 쓰기 위임이 켜진 동안만, 매번 Touch ID 를 받는다
    항목은 「환경/이름」 또는 이름(하나뿐일 때)이다.
    """

    /// arguments 는 실행 파일 이름을 뺀 인자다.
    public static func parse(_ arguments: [String]) throws -> AgentCommandLine {
        switch arguments.first {
        case nil, "help", "-h", "--help":
            guard arguments.count <= 1 else { throw Failure.usage }
            return .help
        case "run":
            let write = arguments.count > 1 && arguments[1] == "--write"
            let rest = Array(arguments.dropFirst(write ? 2 : 1))
            guard rest.count >= 3, !rest[0].isEmpty, rest[0] != "--", rest[1] == "--", !rest[2].isEmpty else {
                throw Failure.usage
            }
            return .run(item: rest[0], command: Array(rest[2...]), write: write)
        case "list":
            guard arguments.count == 1 else { throw Failure.usage }
            return .list
        case "show":
            guard arguments.count == 2, !arguments[1].isEmpty else { throw Failure.usage }
            return .show(item: arguments[1])
        case "connect":
            return try parseConnect(Array(arguments.dropFirst()))
        default:
            throw Failure.usage
        }
    }
}

extension AgentCommandLine {
    /// connect 의 선택(--auth-scheme <json> · --body)은 항목 앞에 둔다. 항목 뒤는 모두 동작과 인자다.
    static func parseConnect(_ arguments: [String]) throws -> AgentCommandLine {
        var rest = arguments[...]
        var scheme: AuthScheme?
        var readsBody = false
        while let first = rest.first, first.hasPrefix("--") {
            rest = rest.dropFirst()
            switch first {
            case "--auth-scheme":
                guard scheme == nil, let json = rest.first,
                      let parsed = try? JSONDecoder().decode(AuthScheme.self, from: Data(json.utf8)) else { throw Failure.usage }
                scheme = parsed
                rest = rest.dropFirst()
            case "--body":
                guard !readsBody else { throw Failure.usage }
                readsBody = true
            default:
                throw Failure.usage
            }
        }
        guard rest.count >= 2, let item = rest.first, !item.isEmpty, !rest[rest.startIndex + 1].isEmpty else { throw Failure.usage }
        return .connect(item: item, action: rest[rest.startIndex + 1], arguments: Array(rest.dropFirst(2)),
                        authScheme: scheme, readsBody: readsBody)
    }

    /// 인증 방식 제안의 형식. 인증 방식이 없는 API 항목을 제안 없이 부르면 거부 사유에 싣는다.
    public static let authSchemeExample = """
    --auth-scheme '{"baseURL":"https://api.example.com","placements":[{"purpose":"appKey","location":"header","name":"X-App-Key"}]}'
    (location: header · query · path, purpose: account · password · appKey · secret · address · general)
    계정과 토큰을 함께 받는 Basic 인증: {"purpose":"account","location":"header","name":"Authorization","basicPassword":"secret"}
    """
}

/// 명령줄 도구의 종료 코드. 명령을 실행했으면 그 명령의 종료 코드를 그대로 쓴다.
public enum AgentExitCode {
    /// 인자가 사용법과 다르다 (sysexits EX_USAGE).
    public static let usage: Int32 = 64
    /// 앱에 연결하지 못했다 (EX_UNAVAILABLE).
    public static let unavailable: Int32 = 69
    /// 앱이 거부했다: 허용 목록 밖 · 승인 취소 · 항목 없음 (EX_NOPERM).
    public static let denied: Int32 = 77
}
