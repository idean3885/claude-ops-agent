import Foundation

/// 인증 방식 (ADR-0053 「도메인」 인증 방식, #1485). 용도별 값을 대상 요청의 어디(헤더 · 경로 · 질의)에 어떤 이름으로 넣는지와
/// 기본 주소다. 값은 담지 않고 용도로 가리킨다. 항목마다 하나다.
/// 자리의 종류는 OpenAPI Security Scheme 의 in(header · query)에 경로를 더한 것이다(ADR-0053 「배경」).
public struct AuthScheme: Equatable, Codable {
    /// 요청을 보낼 기본 주소. http · https 의 절대 주소다.
    public var baseURL: String
    public var placements: [Placement]

    public init(baseURL: String, placements: [Placement]) {
        self.baseURL = baseURL
        self.placements = placements
    }

    /// 용도 하나의 값을 넣을 자리.
    public struct Placement: Equatable, Codable {
        public var purpose: Purpose
        public var location: Location
        /// 헤더 이름 · 질의 키 · 경로 자리 표시.
        public var name: String
        /// 헤더 값 앞에 붙이는 고정 글자(예: 「Bearer 」). 헤더에만 쓴다. 이전 금고 본문에는 없어 nil 로 읽힌다 (#1485).
        public var prefix: String?
        /// HTTP Basic 인증(RFC 7617)이면 암호 쪽 값의 용도 (#1529). purpose 는 계정이고, 요청을 만들 때만 둘을 「계정:암호」로 합쳐 base64 로 넣는다.
        /// 합친 값은 저장하지 않는다. 저장하면 사본이 생겨 토큰을 바꿀 때 어긋난다.
        /// 자리의 종류를 늘리지 않고 없어도 되는 키로 둔다. 종류를 늘리면 이전 버전의 Nook 이 금고 전체를 읽지 못한다.
        public var basicPassword: Purpose?

        public init(purpose: Purpose, location: Location, name: String, prefix: String? = nil, basicPassword: Purpose? = nil) {
            self.purpose = purpose
            self.location = location
            self.name = name
            self.prefix = prefix
            self.basicPassword = basicPassword
        }

        public static func basic(account: Purpose, password: Purpose) -> Placement {
            Placement(purpose: account, location: .header, name: AuthScheme.basicHeader, basicPassword: password)
        }
    }

    public enum Location: String, Codable {
        case header
        case path
        case query
    }

    static let basicHeader = "Authorization"

    public enum Rejection: Error, Equatable {
        /// 기본 주소가 http · https 의 절대 주소가 아니다.
        case invalidBaseURL
        /// 값을 넣을 자리가 없다.
        case noPlacements
        /// 자리의 이름이 비었다.
        case emptyName
        /// 헤더 이름이 RFC 9110 의 token 이 아니다.
        case invalidHeaderName
        /// 같은 자리 · 같은 이름이 둘이다. 한 값이 다른 값을 덮는다.
        case duplicatePlacement
        /// 자리가 가리키는 용도의 필드가 항목에 없다.
        case unknownPurpose
        /// 자리가 가리키는 용도의 필드가 항목에 둘 이상이라 어느 값인지 정해지지 않는다.
        case ambiguousPurpose
        /// 접두가 헤더가 아닌 자리에 있거나, 줄바꿈 · 제어 문자를 담았다.
        case invalidPrefix
        /// Basic 인증이 Authorization 헤더가 아닌 자리에 있거나, 접두를 따로 정했거나, 계정과 암호가 같은 용도를 가리킨다.
        case invalidBasic
    }

    /// 저장 전 검사. purposes 는 항목의 필드 용도들이다.
    public func validate(purposes: [Purpose]) throws {
        guard let url = URL(string: baseURL), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { throw Rejection.invalidBaseURL }
        guard !placements.isEmpty else { throw Rejection.noPlacements }
        var seen: Set<String> = []
        for placement in placements {
            guard !placement.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Rejection.emptyName }
            if placement.location == .header, !Self.isToken(placement.name) { throw Rejection.invalidHeaderName }
            if let prefix = placement.prefix, !prefix.isEmpty {
                guard placement.location == .header,
                      prefix.unicodeScalars.allSatisfy({ !CharacterSet.newlines.union(.controlCharacters).contains($0) }) else {
                    throw Rejection.invalidPrefix
                }
            }
            // 헤더 이름은 대소문자를 가리지 않는다(RFC 9110 §5.1).
            let key = placement.location == .header ? placement.name.lowercased() : placement.name
            guard seen.insert("\(placement.location.rawValue):\(key)").inserted else { throw Rejection.duplicatePlacement }
            if let password = placement.basicPassword {
                guard placement.location == .header, placement.name.caseInsensitiveCompare(Self.basicHeader) == .orderedSame,
                      (placement.prefix ?? "").isEmpty, password != placement.purpose else { throw Rejection.invalidBasic }
            }
            for purpose in [placement.purpose, placement.basicPassword].compactMap({ $0 }) {
                switch purposes.filter({ $0 == purpose }).count {
                case 0: throw Rejection.unknownPurpose
                case 1: break
                default: throw Rejection.ambiguousPurpose
                }
            }
        }
    }

    /// RFC 9110 §5.6.2 token: 1자 이상의 tchar.
    static func isToken(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { tchar.contains($0) }
    }

    private static let tchar: Set<Unicode.Scalar> = {
        var set = Set("!#$%&'*+-.^_`|~".unicodeScalars)
        for range in [("0", "9"), ("A", "Z"), ("a", "z")] {
            let lower = Unicode.Scalar(range.0)!.value, upper = Unicode.Scalar(range.1)!.value
            for value in lower...upper { set.insert(Unicode.Scalar(value)!) }
        }
        return set
    }()
}
