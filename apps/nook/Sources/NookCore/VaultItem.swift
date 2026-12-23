import Foundation

/// 항목 (ADR-0053 「도메인」): 환경 · 이름 · 목적지 · 필드 하나 이상 · 입력 순서 · 위임 · 인증 방식을 가진 단위.
/// 한 목적지에 항목이 여럿일 수 있어 식별자는 목적지가 아니라 id 다. 필드는 값을 담지 않고 금고의 값을 참조한다(#1485).
/// 문자열 출력에는 메모를 싣지 않는다.
public struct VaultItem: Equatable, Codable, Identifiable {
    public let id: UUID
    public var environment: String
    public var name: String
    public var destination: Destination
    public var fields: [Field]
    /// 붙인 태그의 id (ADR-0062). 보이는 순서는 태그 목록이 정하고, 붙인 차례는 뜻이 없다.
    public var tagIDs: [UUID]
    public var inputOrder: [InputStep]
    /// 호스트 같은 부가 정보를 적는 자유 텍스트 (#1472). 금고 안에 항목과 함께 암호화된다.
    /// 값이 아니라 가리지 않지만 로그 · 문자열 출력에는 싣지 않는다.
    public var memo: String?
    /// 어댑터별 위임 (ADR-0053 「도메인」 위임, #1485). 없는 어댑터는 기본(읽기만)이다.
    public var delegations: [AdapterKind: Delegation]
    /// 인증 방식 (ADR-0053 「도메인」 인증 방식, #1485). 정하지 않았으면 nil 이다.
    public var authScheme: AuthScheme?
    /// 에이전트 요청에 쓸 어댑터 (docs/design/secrets.md 「흐름」 어댑터 등록: 항목은 등록한 어댑터를 대상 종류로 고를 수 있다, #1485).
    /// nil 이면 항목 종류로 정한다(deliveryAdapter).
    public var adapter: AdapterKind?
    /// 터널 너머 API (docs/design/secrets.md 「흐름」 에이전트 요청, #1485). API 자격 증명 항목이 터널을 여는 SSH 자격 증명 항목을 가리킨다. 이전 금고는 nil 이다.
    public var tunnel: Tunnel?
    /// 시스템 암호 앱에도 넣어 두었다는 사람의 기록 (#1509). 앱이 확인한 것이 아니다. 계정 · 암호가 바뀌면 암호 앱도 고치라고 알린다.
    public var inPasswordsApp: Bool
    /// 삭제 예정이 된 시각 (docs/design/secrets.md 「흐름」 삭제 · 복구, #1485). nil 이면 삭제 예정이 아니다.
    public internal(set) var deletionRequestedAt: Date?

    public init(id: UUID = UUID(), environment: String, name: String, destination: Destination,
                fields: [Field], inputOrder: [InputStep], memo: String? = nil,
                delegations: [AdapterKind: Delegation] = [:], authScheme: AuthScheme? = nil,
                adapter: AdapterKind? = nil, tunnel: Tunnel? = nil, inPasswordsApp: Bool = false, tagIDs: [UUID] = []) {
        self.id = id
        self.tagIDs = tagIDs
        self.environment = environment
        self.name = name
        self.destination = destination
        self.fields = fields
        self.inputOrder = inputOrder
        self.memo = memo
        self.delegations = delegations
        self.authScheme = authScheme
        self.adapter = adapter
        self.tunnel = tunnel
        self.inPasswordsApp = inPasswordsApp
        deletionRequestedAt = nil
    }

    /// 이전 금고 본문의 allowedCommands(마지막 수단 실행의 허용 목록, ADR-0059 에서 제거)는 키를 두지 않아 읽을 때 무시한다.
    /// 금고 형식 버전은 그대로다. 이전 앱은 이 키가 없으면 빈 목록으로 읽는다.
    enum CodingKeys: String, CodingKey {
        case id, environment, name, tagIDs, destination, fields, inputOrder, memo, delegations, authScheme, adapter, tunnel, inPasswordsApp, deletionRequestedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        environment = try container.decode(String.self, forKey: .environment)
        name = try container.decode(String.self, forKey: .name)
        tagIDs = try container.decodeIfPresent([UUID].self, forKey: .tagIDs) ?? []
        destination = try container.decode(Destination.self, forKey: .destination)
        fields = try container.decode([Field].self, forKey: .fields)
        inputOrder = try container.decode([InputStep].self, forKey: .inputOrder)
        memo = try container.decodeIfPresent(String.self, forKey: .memo)
        delegations = try container.decodeIfPresent([AdapterKind: Delegation].self, forKey: .delegations) ?? [:]
        authScheme = try container.decodeIfPresent(AuthScheme.self, forKey: .authScheme)
        adapter = try container.decodeIfPresent(AdapterKind.self, forKey: .adapter)
        tunnel = try container.decodeIfPresent(Tunnel.self, forKey: .tunnel)
        inPasswordsApp = try container.decodeIfPresent(Bool.self, forKey: .inPasswordsApp) ?? false
        deletionRequestedAt = try container.decodeIfPresent(Date.self, forKey: .deletionRequestedAt)
    }

    /// 목록 · 알림에 보이는 이름. 환경이 있으면 「환경/이름」이다. 에이전트도 이 이름으로 항목을 가리킨다.
    public var reference: String {
        environment.isEmpty ? name : "\(environment)/\(name)"
    }

    /// 항목을 입력할 자리. 웹 호스트 · 데스크톱 도구 · 없음 셋이다.
    public enum Destination: Equatable, Codable {
        case web(host: HostName)
        /// 데스크톱 도구는 번들 ID 로 앞 앱과 맞춰 보고, 표시 이름은 목록에만 쓴다.
        case tool(bundleID: String, displayName: String)
        case none

        /// 목록에 보이는 목적지. 값이 아니라 호스트 · 도구 이름만이다.
        public var label: String {
            switch self {
            case .web(let host): return host.value
            case .tool(_, let displayName): return displayName
            case .none: return "목적지 없음"
            }
        }

        /// 웹 목적지면 그 호스트. 로그는 호스트 이름만 남긴다.
        public var webHost: HostName? {
            if case .web(let host) = self { return host }
            return nil
        }
    }

    /// 항목 안에서 용도 하나와 값 하나를 잇는 자리 (ADR-0053 「도메인」 필드, #1485). 값은 복사하지 않고 id 로 참조한다.
    /// 이전 금고 본문의 environmentName(마지막 수단 실행의 환경 변수 이름, ADR-0059 에서 제거)은 읽을 때 무시한다.
    public struct Field: Equatable, Codable {
        public var name: String
        public var purpose: Purpose
        public var valueID: UUID
        /// 이 필드의 암호를 만든 생성 규칙 (ADR-0062 결정 7). 다음에 생성기를 열면 같은 규칙으로 만든다. 암호는 담지 않는다.
        public var passwordRule: PasswordRule?

        public init(name: String, purpose: Purpose, valueID: UUID, passwordRule: PasswordRule? = nil) {
            self.passwordRule = passwordRule
            self.name = name
            self.purpose = purpose
            self.valueID = valueID
        }

        /// 파일 키 칸. 파일 키 용도의 칸만 파일 값을 참조한다(VaultContents.save 가 맞춰 본다).
        public var isFile: Bool { purpose == .fileKey }
    }

    /// 터널: viaItemID 의 SSH 자격 증명 항목으로 remoteHost:remotePort 에 이르는 로컬 포워딩을 연다. 주소 · 포트는 값이 아니다.
    public struct Tunnel: Equatable, Codable {
        public var viaItemID: UUID
        public var remoteHost: String
        public var remotePort: Int

        public init(viaItemID: UUID, remoteHost: String, remotePort: Int) {
            self.viaItemID = viaItemID
            self.remoteHost = remoteHost
            self.remotePort = remotePort
        }

        /// 원격 주소는 호스트 이름 · IPv4 글자만(ssh -L 인자에 그대로 들어간다), 포트는 1...65535 다.
        public var isValid: Bool {
            !remoteHost.isEmpty && remoteHost.unicodeScalars.allSatisfy { Self.hostCharacters.contains($0) }
                && (1...65535).contains(remotePort)
        }

        static let hostCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
    }

    /// 에이전트 요청(nook secrets connect)에 쓸 어댑터: 정해 둔 것, 없으면 항목 종류(SSH 자격 증명 → SSH, API 자격 증명 → API 통신).
    /// 로그인 · 일반 항목은 에이전트가 쓸 어댑터가 없다. 타이핑은 단축키 입력이 쓴다.
    public var deliveryAdapter: AdapterKind? {
        adapter ?? credentialKind.deliveryAdapter
    }

    /// 단축키 입력에서 타이핑할 필드와 Tab · Enter 의 순서 한 칸.
    public enum InputStep: Equatable, Codable {
        case field(name: String)
        case tab
        case enter
    }

    public func field(named fieldName: String) -> Field? {
        fields.first { $0.name == fieldName }
    }

    public enum Rejection: Error, Equatable {
        case emptyName
        case noFields
        case emptyFieldName
        case duplicateFieldName
        case unknownFieldInOrder
        /// 입력 순서가 파일 키를 가리킨다. 파일 키는 타이핑하지 않는다 (#1479).
        case fileFieldInOrder
        /// 터널의 원격 주소 · 포트가 형식 밖이거나 자기 자신을 가리킨다 (#1485).
        case invalidTunnel
        /// 칸이 가리키는 값이 금고에 없다 (#1485).
        case missingValue
        /// 파일 키 용도의 칸이 텍스트 값을, 다른 용도의 칸이 파일 값을 가리킨다 (#1485).
        case purposeKindMismatch
        /// 붙여 넣을 파일 키가 글(UTF-8)이 아니다. 바이너리 키는 붙여 넣지 않는다 (#1544).
        case fileKeyNotText
    }

    /// 실제로 타이핑하는 순서. 화면에 보이는 필드 순서대로 치고, Tab · Enter 의 자리와 타이핑하지 않는 필드는 저장된 대로 둔다.
    /// 저장된 inputOrder 를 그대로 치면, 편집 화면에서 줄을 옮긴 항목이 이전 순서로 쳐져 암호가 아이디 입력란에 들어간다.
    /// 같은 필드를 두 번 치거나 없는 필드를 가리키는 순서는 맞춰 채울 수 없어 저장된 그대로다(없는 필드는 치기 전에 걸린다).
    /// 「입력」이 보내는 순서. 저장된 입력 순서(typingOrder)이고, 텍스트 칸 없이 파일 키만 있는 항목은 첫 파일 키 하나를 붙여 넣는다 (#1544).
    /// 키 입력 프롬프트에 PEM 을 넣는 항목이다. 텍스트 칸과 섞인 항목은 붙여 넣은 키가 다음 입력란에 들어가므로 붙여 넣지 않는다.
    /// 저장하는 입력 순서에는 넣지 않는다. 파일 키는 입력 순서에 들 수 없다(validate).
    public var deliveryOrder: [InputStep] {
        if inputOrder.isEmpty, !fields.contains(where: { !$0.isFile }), let key = fields.first(where: \.isFile) {
            return [.field(name: key.name)]
        }
        return withoutLoginURL(typingOrder)
    }

    public var typingOrder: [InputStep] {
        let slots = inputOrder.compactMap { step -> String? in
            if case .field(let name) = step { return name }
            return nil
        }
        var shown = fields.map(\.name).filter(Set(slots).contains)
        guard shown.count == slots.count else { return inputOrder }
        return inputOrder.map { step in
            if case .field = step { return .field(name: shown.removeFirst()) }
            return step
        }
    }

    /// 로그인 항목의 주소(URL)를 뺀 순서 (#1564). 로그인 URL 은 어디에 쓰는 계정인지 보이는 안내 값이라, 치면 다음 입력란에 URL 이 들어간다.
    /// 보낼 때만 빼고 저장된 순서에는 남긴다. 지우면 용도를 일반으로 바꿔도 다시 입력할 길이 없다.
    /// 등록 · 편집 · 참조 추가 중 어디서 더했든 여기 한 곳에서 뺀다. 필드와 이어진 Tab 하나도 함께 뺀다(남기면 입력란을 하나 건너뛴다).
    private func withoutLoginURL(_ steps: [InputStep]) -> [InputStep] {
        guard credentialKind == .login else { return steps }
        var order = steps
        for field in fields where field.purpose == .address {
            while let index = order.firstIndex(of: .field(name: field.name)) {
                order.remove(at: index)
                if index > 0, order[index - 1] == .tab {
                    order.remove(at: index - 1)
                } else if order.indices.contains(index), order[index] == .tab {
                    order.remove(at: index)
                }
            }
        }
        return order
    }

    /// 저장 전 검사. 필드는 하나 이상이고(ADR-0053 「도메인」), 입력 순서가 필드를 이름으로 가리키므로
    /// 필드 이름은 비지 않고 겹치지 않으며, 순서의 필드는 모두 있어야 한다. 인증 방식이 있으면 그 검사도 통과해야 한다.
    /// 칸이 가리키는 값이 있는지는 금고 본문이 본다(VaultContents.save).
    public func validate() throws {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Rejection.emptyName }
        guard !fields.isEmpty else { throw Rejection.noFields }
        let names = fields.map(\.name)
        guard names.allSatisfy({ !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { throw Rejection.emptyFieldName }
        guard Set(names).count == names.count else { throw Rejection.duplicateFieldName }
        for case .field(let fieldName) in inputOrder {
            guard let field = field(named: fieldName) else { throw Rejection.unknownFieldInOrder }
            guard !field.isFile else { throw Rejection.fileFieldInOrder }
        }
        if let tunnel, !tunnel.isValid || tunnel.viaItemID == id { throw Rejection.invalidTunnel }
        try authScheme?.validate(purposes: fields.map(\.purpose))
    }
}

/// 타이핑 단계. 키 입력기가 이 순서대로 보낸다.
public enum TypingStep: Equatable {
    case text(String)
    /// 클립보드에 잠깐 올려 붙여 넣는 글. 파일 키(PEM)만 이 단계로 보낸다 (#1544).
    case paste(String)
    case tab
    case enter
}

/// 웹 목적지의 기본 칸과 기본 입력 순서 (ADR-0053 「도메인」 입력 순서: 웹 기본값은 아이디 → Tab → 암호).
public enum WebDefaults {
    public static let usernameField = "아이디"
    public static let passwordField = "암호"

    public static let inputOrder: [VaultItem.InputStep] = [.field(name: usernameField), .tab, .field(name: passwordField)]
}

private let masked = "<masked>"

extension VaultItem: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let fieldList = fields.map(\.description).joined(separator: ", ")
        return "VaultItem(id: \(id), environment: \(environment), name: \(name), destination: \(destination.label), fields: [\(fieldList)], deletionPending: \(deletionRequestedAt != nil))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["id": id, "environment": environment, "name": name,
                                "destination": destination.label, "fields": fields.map(\.description)])
    }
}

extension VaultItem.Field: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "Field(name: \(name), purpose: \(purpose.rawValue), valueID: \(valueID))" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["name": name, "purpose": purpose.rawValue, "valueID": valueID])
    }
}

extension TypingStep: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .text: return "text(\(masked))"
        case .paste: return "paste(\(masked))"
        case .tab: return "tab"
        case .enter: return "enter"
        }
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror { Mirror(self, children: ["step": description]) }
}
