import Foundation

/// 용도 (ADR-0053 「도메인」 용도, #1485). 필드가 대상에서 무엇으로 쓰이는지다. 필드마다 하나다.
/// 인증 방식과 어댑터는 용도를 보고 값을 넣을 자리를 정한다. 일반은 리전 · 테넌트처럼 비밀이 아닌 설정값이다(이슈 「항목 모델」).
public enum Purpose: String, Codable, CaseIterable {
    case account
    case password
    case fileKey
    case appKey
    case secret
    case address
    case general

    /// 화면에 보이는 이름.
    public var label: String {
        switch self {
        case .account: return "계정"
        case .password: return "암호"
        case .fileKey: return "파일 키"
        case .appKey: return "앱키"
        case .secret: return "시크릿"
        case .address: return "주소"
        case .general: return "일반"
        }
    }

    /// 화면에서 값을 가리는 것이 기본인가 (#1552). 암호 · 앱키 · 시크릿 · 파일 키는 가리고, 계정 · 주소 · 일반은 보인다.
    /// 저장 · 로그 · 에이전트 출력의 가림(값의 isSecret)과는 따로다. 이것은 사람이 보는 화면의 기본값이다.
    public var hidesValue: Bool {
        switch self {
        case .password, .appKey, .secret, .fileKey: return true
        case .account, .address, .general: return false
        }
    }

    /// 용도를 정하지 않은 필드(옛 금고 · 용도를 고르지 않은 등록 줄 · 키체인 이관)의 용도를 보수적으로 고른다 (#1485).
    /// 파일은 파일 키, 비밀은 암호, 웹 기본 아이디 칸(비밀 아님)은 계정, 그 밖은 일반이다.
    /// 앱키 · 시크릿 · 주소는 이름만으로 가려내지 않는다. 잘못 고르면 인증 방식이 엉뚱한 값을 대상에 넣는다.
    public static func inferred(kind: VaultValue.Kind, isSecret: Bool, name: String) -> Purpose {
        if kind == .file { return .fileKey }
        if isSecret { return .password }
        if name.trimmingCharacters(in: .whitespaces) == WebDefaults.usernameField { return .account }
        return .general
    }
}

/// 항목 종류 (#1485 「항목 모델」). 저장하지 않고 필드 용도로 정한다.
public enum CredentialKind: String, Equatable {
    /// 파일 키가 있다.
    case ssh
    /// 파일 키가 없고 앱키 · 시크릿이 있다.
    case api
    /// 계정 · 암호로 웹 · 도구에 로그인한다.
    case login
    /// 일반 · 주소 필드만 있다.
    case general
}

extension VaultItem {
    /// 용도로 정한 항목 종류. 파일 키 → SSH, 앱키 · 시크릿 → API, 계정 · 암호 → 로그인 순으로 먼저 맞는 것이다.
    public var credentialKind: CredentialKind {
        CredentialKind.of(purposes: Set(fields.map(\.purpose)))
    }
}

extension CredentialKind {
    /// 필드 용도들로 정한 종류. 편집 화면(RegisterForm)도 같은 규칙을 쓴다.
    public static func of(purposes: Set<Purpose>) -> CredentialKind {
        if purposes.contains(.fileKey) { return .ssh }
        if !purposes.isDisjoint(with: [.appKey, .secret]) { return .api }
        if !purposes.isDisjoint(with: [.account, .password]) { return .login }
        return .general
    }

    /// 어댑터를 정하지 않은 항목이 에이전트 요청에 쓰는 어댑터. 로그인 · 일반은 없다(타이핑은 단축키 입력이 쓴다).
    public var deliveryAdapter: AdapterKind? {
        switch self {
        case .ssh: return .ssh
        case .api: return .api
        case .login, .general: return nil
        }
    }
}
