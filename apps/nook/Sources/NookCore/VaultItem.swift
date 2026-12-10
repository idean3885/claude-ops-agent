import Foundation

/// 항목 (ADR-0053 「도메인」): 환경 · 이름 · 목적지 · 필드 하나 이상 · 입력 순서를 가진 단위.
/// 한 목적지에 항목이 여럿일 수 있어 식별자는 목적지가 아니라 id 다. 문자열 출력에는 필드 값과 메모를 싣지 않는다.
public struct VaultItem: Equatable, Codable, Identifiable {
    public let id: UUID
    public var environment: String
    public var name: String
    public var destination: Destination
    public var fields: [Field]
    public var inputOrder: [InputStep]
    /// 에이전트가 이 항목의 칸을 환경 변수로 넣어 실행할 수 있는 명령 (ADR-0053 「도메인」 허용 목록, #1468).
    /// 비어 있으면 어떤 명령도 실행하지 않는다(디폴트 디나이).
    public var allowedCommands: [AllowedCommand]
    /// 호스트 같은 부가 정보를 적는 자유 텍스트 (#1472). 금고 안에 항목과 함께 암호화된다.
    /// 값이 아니라 가리지 않지만 로그 · 문자열 출력에는 싣지 않는다.
    public var memo: String?
    /// 파일 키 항목의 SSH 위임 (#1483). nil 이면 기본(조회만, delegation)이다. 파일 키가 없는 항목에는 두지 않는다.
    public var sshDelegation: SSHDelegation?

    public init(id: UUID = UUID(), environment: String, name: String, destination: Destination,
                fields: [Field], inputOrder: [InputStep], allowedCommands: [AllowedCommand] = [], memo: String? = nil,
                sshDelegation: SSHDelegation? = nil) {
        self.id = id
        self.environment = environment
        self.name = name
        self.destination = destination
        self.fields = fields
        self.inputOrder = inputOrder
        self.allowedCommands = allowedCommands
        self.memo = memo
        self.sshDelegation = sshDelegation
    }

    enum CodingKeys: String, CodingKey {
        case id, environment, name, destination, fields, inputOrder, allowedCommands, memo, sshDelegation
    }

    /// #1468 이전 금고 본문에는 허용 목록이 없다. 없으면 빈 목록(전부 거부)으로 읽는다.
    /// #1472 이전 금고 본문에는 메모가 없다. 없으면 nil 로 읽는다.
    /// #1483 이전 금고 본문에는 SSH 위임이 없다. 없으면 nil(기본: 조회만)로 읽는다.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        environment = try container.decode(String.self, forKey: .environment)
        name = try container.decode(String.self, forKey: .name)
        destination = try container.decode(Destination.self, forKey: .destination)
        fields = try container.decode([Field].self, forKey: .fields)
        inputOrder = try container.decode([InputStep].self, forKey: .inputOrder)
        allowedCommands = try container.decodeIfPresent([AllowedCommand].self, forKey: .allowedCommands) ?? []
        memo = try container.decodeIfPresent(String.self, forKey: .memo)
        sshDelegation = try container.decodeIfPresent(SSHDelegation.self, forKey: .sshDelegation)
    }

    /// 목록 · 알림 · 사용 기록에 보이는 이름. 환경이 있으면 「환경/이름」이다. 에이전트도 이 이름으로 항목을 가리킨다.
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

    /// 항목 안의 이름 붙은 값 하나(아이디 · 암호 · 키 · 토큰 등). 비밀 칸은 보안 입력칸으로 받는다.
    /// 파일 키(#1479)는 PEM 같은 파일 내용을 담는다. 값은 내용 바이트의 base64 이고, 원래 파일 이름은 표시용으로만 둔다(경로는 두지 않는다).
    public struct Field: Equatable, Codable {
        public var name: String
        public var value: String
        public var isSecret: Bool
        /// 에이전트 실행에서 이 칸 값을 넣을 환경 변수 이름. nil 이면 칸 이름에서 만든 기본 이름을 쓴다(#1468).
        /// 이전 금고 본문에는 없어 nil 로 읽힌다.
        public var environmentName: String?
        public var kind: Kind
        /// 파일 키의 원래 파일 이름. 텍스트 칸은 nil 이다.
        public var fileName: String?

        /// 칸의 종류. 텍스트는 타이핑 · 복사 · 환경 변수 값으로 쓰고, 파일은 실행 동안만 임시 파일로 꺼내 그 경로를 쓴다.
        public enum Kind: String, Codable {
            case text
            case file
        }

        public init(name: String, value: String, isSecret: Bool, environmentName: String? = nil) {
            self.name = name
            self.value = value
            self.isSecret = isSecret
            self.environmentName = environmentName
            kind = .text
            fileName = nil
        }

        /// 파일 키 칸. 파일 키는 늘 비밀이다.
        public static func file(name: String, contents: Data, fileName: String, environmentName: String? = nil) -> Field {
            var field = Field(name: name, value: contents.base64EncodedString(), isSecret: true, environmentName: environmentName)
            field.kind = .file
            field.fileName = fileName
            return field
        }

        public var isFile: Bool { kind == .file }

        /// 파일 키의 내용 바이트. 텍스트 칸이면 nil 이다.
        public var fileContents: Data? {
            isFile ? Data(base64Encoded: value) : nil
        }

        enum CodingKeys: String, CodingKey {
            case name, value, isSecret, environmentName, kind, fileName
        }

        /// #1479 이전 금고 본문의 칸에는 종류가 없다. 없으면 텍스트로 읽는다.
        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            value = try container.decode(String.self, forKey: .value)
            isSecret = try container.decode(Bool.self, forKey: .isSecret)
            environmentName = try container.decodeIfPresent(String.self, forKey: .environmentName)
            kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .text
            fileName = try container.decodeIfPresent(String.self, forKey: .fileName)
        }

        /// 실행에 쓰는 환경 변수 이름. 정한 이름이 있으면 그것, 없으면 칸 이름의 기본 이름이다. 둘 다 없으면 nil.
        public var effectiveEnvironmentName: String? {
            if let environmentName, !environmentName.isEmpty { return environmentName }
            return EnvironmentName.defaultName(for: name)
        }
    }

    /// 단축키 입력에서 타이핑할 필드와 Tab · Enter 의 순서 한 칸.
    public enum InputStep: Equatable, Codable {
        case field(name: String)
        case tab
        case enter
    }

    /// 입력 순서를 타이핑 단계로 바꾼다. 순서가 가리키는 필드가 없으면 아무것도 타이핑하지 않도록 실패한다.
    public func typingSteps() throws -> [TypingStep] {
        try inputOrder.map { step in
            switch step {
            case .field(let fieldName):
                guard let field = field(named: fieldName) else { throw Rejection.unknownFieldInOrder }
                // 파일 키는 타이핑하지 않는다. 내용(PEM 등)을 앞 앱에 쳐 넣으면 값이 화면 · 입력 기록에 남는다 (#1479).
                guard !field.isFile else { throw Rejection.fileFieldInOrder }
                return .text(field.value)
            case .tab: return .tab
            case .enter: return .enter
            }
        }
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
        /// 정한 환경 변수 이름이 [A-Z_][A-Z0-9_]* 가 아니다.
        case invalidEnvironmentName
        /// 두 칸이 같은 환경 변수로 들어간다. 한 값이 다른 값을 덮는다.
        case duplicateEnvironmentName
        /// 허용 명령이 있는데 환경 변수 이름이 없는 칸이 있다(기본 이름을 만들 수 없는 칸 이름).
        case missingEnvironmentName
        /// 허용 명령의 실행 파일이 절대 경로가 아니다.
        case relativeCommandPath
    }

    /// 저장 전 검사. 필드는 하나 이상이고(ADR-0053 「도메인」), 입력 순서가 필드를 이름으로 가리키므로
    /// 필드 이름은 비지 않고 겹치지 않으며, 순서의 필드는 모두 있어야 한다.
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
        try validateAgentSettings()
    }

    /// 에이전트 실행 설정 검사 (#1468). 정한 환경 변수 이름은 형식을 지키고 칸끼리 겹치지 않으며,
    /// 허용 명령이 있으면 모든 칸이 환경 변수 이름을 가져야 한다. 허용 명령은 절대 경로다.
    private func validateAgentSettings() throws {
        for field in fields {
            if let explicit = field.environmentName, !explicit.isEmpty, !EnvironmentName.isValid(explicit) {
                throw Rejection.invalidEnvironmentName
            }
        }
        let environmentNames = fields.compactMap(\.effectiveEnvironmentName)
        guard Set(environmentNames).count == environmentNames.count else { throw Rejection.duplicateEnvironmentName }
        guard allowedCommands.allSatisfy({ $0.executable.hasPrefix("/") }) else { throw Rejection.relativeCommandPath }
        if !allowedCommands.isEmpty, environmentNames.count != fields.count { throw Rejection.missingEnvironmentName }
    }
}

/// 타이핑 단계. 키 입력기가 이 순서대로 보낸다.
public enum TypingStep: Equatable {
    case text(String)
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
        return "VaultItem(id: \(id), environment: \(environment), name: \(name), destination: \(destination.label), fields: [\(fieldList)], allowedCommands: \(allowedCommands.count))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["id": id, "environment": environment, "name": name,
                                "destination": destination.label, "fields": fields.map(\.description)])
    }
}

extension VaultItem.Field: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "Field(name: \(name), kind: \(kind.rawValue), value: \(masked), isSecret: \(isSecret))" }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: ["name": name, "kind": kind.rawValue, "value": masked, "isSecret": isSecret])
    }
}

extension TypingStep: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        switch self {
        case .text: return "text(\(masked))"
        case .tab: return "tab"
        case .enter: return "enter"
        }
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror { Mirror(self, children: ["step": description]) }
}
