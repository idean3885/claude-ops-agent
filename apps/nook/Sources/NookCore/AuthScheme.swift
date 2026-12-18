import Foundation

/// 인증 방식 (ADR-0053 「도메인」 인증 방식, #1485). 용도별 값을 대상 요청의 어디(헤더 · 경로 · 질의)에 어떤 이름으로 넣는지와
/// 기본 주소다. 값은 담지 않고 용도로 가리킨다. 항목마다 하나다.
/// 자리의 종류는 OpenAPI Security Scheme 의 in(header · query)에 경로를 더한 것이다(ADR-0053 「배경」).
/// 토큰 발급(token)이 있으면 본 요청 전에 발급 주소로 토큰을 받아 헤더에 넣는다(ADR-0059 결정 3).
public struct AuthScheme: Equatable, Codable {
    /// 요청을 보낼 기본 주소. http · https 의 절대 주소다.
    public var baseURL: String
    public var placements: [Placement]
    /// 토큰 발급 단계. 없어도 되는 키라 이전 금고 · 이전 버전이 만든 제안은 nil 로 읽힌다.
    /// 자리의 종류(Location)를 늘리지 않고 키로 둔다. 종류를 늘리면 이전 버전의 Nook 이 금고 전체를 읽지 못한다.
    /// 이전 버전은 이 키를 모르고 무시하므로 토큰 없이 본 요청만 보낸다(대상이 거부한다).
    public var token: TokenIssue?

    public init(baseURL: String, placements: [Placement], token: TokenIssue? = nil) {
        self.baseURL = baseURL
        self.placements = placements
        self.token = token
    }

    /// 토큰 발급 (ADR-0059 결정 3). 발급 주소 · 메서드 · 본문 틀 · 토큰 위치 · 토큰을 넣을 헤더다. 값은 담지 않는다.
    /// 본문 틀의 자리 표시 `{{용도}}`(예: `{{account}}` · `{{password}}`)는 요청할 때 그 용도의 값을 JSON 문자열로 이스케이프해 넣는다.
    /// 그래서 자리 표시는 JSON 문자열 안(따옴표 사이)에 둔다. 발급 주소는 기본 주소와 다른 호스트일 수 있다.
    public struct TokenIssue: Equatable, Codable {
        /// 발급 주소. http · https 의 절대 주소다.
        public var url: String
        /// HTTP 메서드. 없으면 POST 다.
        public var method: String?
        /// JSON 본문 틀.
        public var body: String
        /// 응답에서 토큰을 꺼낼 자리.
        public var from: TokenSource
        /// 토큰을 넣을 본 요청의 헤더 이름.
        public var header: String
        /// 토큰 앞에 붙이는 고정 글자(예: 「Bearer 」).
        public var prefix: String?

        public init(url: String, method: String? = nil, body: String, from: TokenSource, header: String, prefix: String? = nil) {
            self.url = url
            self.method = method
            self.body = body
            self.from = from
            self.header = header
            self.prefix = prefix
        }

        /// 보낼 메서드. 정하지 않았으면 POST.
        public var effectiveMethod: String { (method ?? "POST").uppercased() }

        /// 본문 틀의 자리 표시가 가리키는 이름들(나온 순서, 겹침 포함).
        public var placeholderNames: [String] {
            TokenTemplate.placeholders(in: body).map(\.name)
        }
    }

    /// 응답에서 토큰을 꺼낼 자리. 둘 중 정확히 하나를 정한다.
    public struct TokenSource: Equatable, Codable {
        /// 응답 JSON 의 위치(RFC 6901 JSON Pointer, 예: `/access/token/id`).
        public var jsonPointer: String?
        /// 응답 헤더 이름(예: `X-Subject-Token`).
        public var responseHeader: String?

        public init(jsonPointer: String? = nil, responseHeader: String? = nil) {
            self.jsonPointer = jsonPointer
            self.responseHeader = responseHeader
        }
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
        /// 토큰 발급 주소가 http · https 의 절대 주소가 아니거나, 메서드가 RFC 9110 의 token 이 아니다.
        case invalidTokenRequest
        /// 토큰 위치가 JSON 위치 · 응답 헤더 중 정확히 하나가 아니거나 형식이 틀렸다.
        case invalidTokenSource
        /// 본문 틀의 자리 표시가 용도 이름이 아니다.
        case unknownPlaceholder
        /// 본문 틀의 자리 표시를 빈 값으로 채워도 JSON 으로 읽히지 않는다.
        case invalidTokenBody
    }

    /// 저장 전 검사. purposes 는 항목의 필드 용도들이다.
    /// 토큰 발급이 있으면 자리가 없어도 된다. 그 대상은 발급한 토큰 헤더 하나로 인증하고, 자리를 강제하면 발급에 쓴 값을
    /// 본 요청에도 실어 보내게 된다(값이 가는 곳이 늘어난다).
    public func validate(purposes: [Purpose]) throws {
        guard Self.isHTTPURL(baseURL) else { throw Rejection.invalidBaseURL }
        guard !placements.isEmpty || token != nil else { throw Rejection.noPlacements }
        var seen: Set<String> = []
        for placement in placements {
            guard !placement.name.trimmingCharacters(in: .whitespaces).isEmpty else { throw Rejection.emptyName }
            if placement.location == .header, !Self.isToken(placement.name) { throw Rejection.invalidHeaderName }
            if let prefix = placement.prefix, !prefix.isEmpty {
                guard placement.location == .header, Self.isHeaderText(prefix) else {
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
                try Self.checkSingle(purpose, in: purposes)
            }
        }
        if let token {
            try Self.validate(token, purposes: purposes, headerKeys: seen)
        }
    }

    /// 토큰 발급 검사. headerKeys 는 자리가 이미 쓰는 「위치:이름」이다(토큰 헤더가 자리 헤더를 덮지 않게).
    private static func validate(_ token: TokenIssue, purposes: [Purpose], headerKeys: Set<String>) throws {
        guard isHTTPURL(token.url), isToken(token.effectiveMethod) else { throw Rejection.invalidTokenRequest }
        guard isToken(token.header) else { throw Rejection.invalidHeaderName }
        guard !headerKeys.contains("\(Location.header.rawValue):\(token.header.lowercased())") else { throw Rejection.duplicatePlacement }
        if let prefix = token.prefix, !prefix.isEmpty, !isHeaderText(prefix) { throw Rejection.invalidPrefix }
        switch (token.from.jsonPointer, token.from.responseHeader) {
        case (let pointer?, nil):
            guard JSONPointer.isValid(pointer) else { throw Rejection.invalidTokenSource }
        case (nil, let header?):
            guard isToken(header) else { throw Rejection.invalidTokenSource }
        default:
            throw Rejection.invalidTokenSource
        }
        for name in token.placeholderNames {
            guard let purpose = Purpose(rawValue: name) else { throw Rejection.unknownPlaceholder }
            try checkSingle(purpose, in: purposes)
        }
        let empty = TokenTemplate.filled(token.body) { _ in "" }
        guard (try? JSONSerialization.jsonObject(with: Data(empty.utf8), options: [.fragmentsAllowed])) != nil else {
            throw Rejection.invalidTokenBody
        }
    }

    /// 자리가 가리키는 용도의 필드가 항목에 정확히 하나다.
    private static func checkSingle(_ purpose: Purpose, in purposes: [Purpose]) throws {
        switch purposes.filter({ $0 == purpose }).count {
        case 0: throw Rejection.unknownPurpose
        case 1: break
        default: throw Rejection.ambiguousPurpose
        }
    }

    /// http · https 의 절대 주소이고 호스트가 있다.
    static func isHTTPURL(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return false }
        return true
    }

    /// 헤더 값에 넣어도 되는 글자: 줄바꿈 · 제어 문자가 없다.
    static func isHeaderText(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy { !CharacterSet.newlines.union(.controlCharacters).contains($0) }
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

/// 토큰 발급 본문 틀의 자리 표시 `{{이름}}` (ADR-0059 결정 3). 순수 함수다.
public enum TokenTemplate {
    struct Placeholder {
        let name: String
        let range: Range<String.Index>
    }

    /// 틀에서 `{{` 와 `}}` 사이가 영문 · 숫자 · 밑줄인 자리. 그 밖의 `{{` 는 틀의 글자 그대로다.
    static func placeholders(in template: String) -> [Placeholder] {
        var found: [Placeholder] = []
        var cursor = template.startIndex
        while let open = template.range(of: "{{", range: cursor..<template.endIndex) {
            guard let close = template.range(of: "}}", range: open.upperBound..<template.endIndex) else { break }
            let name = String(template[open.upperBound..<close.lowerBound])
            if !name.isEmpty, name.unicodeScalars.allSatisfy({ nameCharacters.contains($0) }) {
                found.append(Placeholder(name: name, range: open.lowerBound..<close.upperBound))
                cursor = close.upperBound
            } else {
                cursor = template.index(after: open.lowerBound)
            }
        }
        return found
    }

    /// 자리 표시마다 value(이름)를 JSON 문자열 안에 쓸 수 있게 이스케이프해 넣는다.
    static func filled(_ template: String, value: (String) throws -> String) rethrows -> String {
        var result = ""
        var cursor = template.startIndex
        for placeholder in placeholders(in: template) {
            result += template[cursor..<placeholder.range.lowerBound]
            result += jsonEscaped(try value(placeholder.name))
            cursor = placeholder.range.upperBound
        }
        return result + template[cursor...]
    }

    /// RFC 8259 §7: 큰따옴표 · 역슬래시 · 제어 문자(U+0000-U+001F)를 이스케이프한다.
    static func jsonEscaped(_ text: String) -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            case _ where scalar.value < 0x20: escaped += String(format: "\\u%04x", scalar.value)
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped
    }

    private static let nameCharacters = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
}

/// RFC 6901 JSON Pointer. 순수 함수다.
public enum JSONPointer {
    /// 빈 문자열(문서 전체)이거나 「/」로 시작하고, 「~」 뒤는 0 · 1 뿐이다.
    static func isValid(_ pointer: String) -> Bool {
        guard pointer.isEmpty || pointer.hasPrefix("/") else { return false }
        var scalars = pointer.unicodeScalars.makeIterator()
        while let scalar = scalars.next() {
            if scalar == "~" {
                guard let next = scalars.next(), next == "0" || next == "1" else { return false }
            }
        }
        return true
    }

    /// document 에서 pointer 가 가리키는 값. 없으면 nil.
    static func resolve(_ pointer: String, in document: Any) -> Any? {
        guard isValid(pointer) else { return nil }
        guard !pointer.isEmpty else { return document }
        var current: Any = document
        for raw in pointer.dropFirst().split(separator: "/", omittingEmptySubsequences: false) {
            let token = raw.replacingOccurrences(of: "~1", with: "/").replacingOccurrences(of: "~0", with: "~")
            if let object = current as? [String: Any] {
                guard let next = object[token] else { return nil }
                current = next
            } else if let array = current as? [Any] {
                // 배열 색인은 0 이거나 0 으로 시작하지 않는 10진수다(RFC 6901 §4).
                guard token == "0" || (!token.hasPrefix("0") && !token.isEmpty && token.allSatisfy(\.isASCII) && token.allSatisfy(\.isNumber)),
                      let index = Int(token), array.indices.contains(index) else { return nil }
                current = array[index]
            } else {
                return nil
            }
        }
        return current
    }
}
