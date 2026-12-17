import Foundation

/// API 통신 어댑터 (ADR-0053 「도메인」 어댑터 · 인증 방식, docs/design/secrets.md 「흐름」 에이전트 요청, #1485).
///
/// 동작은 HTTP 메서드이고 인자는 요청 경로 하나다(`nook connect <항목> GET /path`). GET · HEAD 만 읽기, 그 밖은 쓰기다.
/// 시스템 curl 을 `-q -K -` 로 띄우고 설정(url · header · 기타)을 표준 입력으로만 넘긴다. 명령 인자 · 환경 변수에는 값이 없다.
/// 최종 주소는 기본 주소의 scheme · host · port 밖으로 나가지 않는다. 터널이 열려 있으면 그 host:port 로의 연결을
/// 127.0.0.1 의 터널 포트로 돌린다(curl connect-to). 주소는 그대로라 TLS 의 호스트 확인이 깨지지 않는다.
/// 리다이렉트는 따라가지 않는다(값을 실은 요청이 다른 곳으로 가지 않게).
public final class APIAdapter: CredentialAdapter {
    public static let defaultExecutable = "/usr/bin/curl"
    public let kind = AdapterKind.api

    private let runner: CommandRunning
    private let executable: String

    public init(runner: CommandRunning, executable: String = APIAdapter.defaultExecutable) {
        self.runner = runner
        self.executable = executable
    }

    public func access(of request: DeliveryRequest) throws -> Access {
        let method = try APIRequest.method(request.action)
        _ = try APIRequest.path(request.arguments)
        guard request.authScheme != nil else { throw AdapterRejection.missingAuthScheme }
        return ["GET", "HEAD"].contains(method) ? .read : .write
    }

    public func deliver(_ request: DeliveryRequest, context: DeliveryContext, output: @escaping (AgentOutputStream, Data) -> Void,
                        completion: @escaping (DeliveryOutcome) -> Void) throws -> CommandHandle {
        guard let scheme = request.authScheme else { throw AdapterRejection.missingAuthScheme }
        let built = try APIRequest.build(scheme, method: try APIRequest.method(request.action),
                                         path: try APIRequest.path(request.arguments), fields: context.fields,
                                         tunnelPort: context.tunnelPort)
        let config = try CurlConfig.render(built, body: context.body)
        let launch = CommandLaunch(executable: executable, arguments: ["-q", "-K", "-"], environment: [:],
                                   workingDirectory: context.workingDirectory, secrets: context.secrets + built.derivedSecrets,
                                   standardInput: Data(config.utf8))
        let status = StatusCapture()
        do {
            return try runner.start(launch, output: { stream, data in
                if stream == .standardError { status.append(data) } else { output(stream, data) }
            }) { code in
                let (rest, httpStatus) = status.finish()
                if !rest.isEmpty { output(.standardError, rest) }
                completion(DeliveryOutcome(exitCode: code, accepted: code == 0 && httpStatus.map { (200..<300).contains($0) } == true))
            }
        } catch {
            throw AdapterRejection.launchFailed
        }
    }
}

/// curl 이 표준 에러 끝에 쓰는 HTTP 상태 줄을 떼어 낸다. 상태 코드는 값이 아니다. 표준 에러(오류 문구)는 짧아 끝까지 모은다.
private final class StatusCapture {
    private let lock = NSLock()
    private var data = Data()

    func append(_ chunk: Data) {
        lock.lock()
        data += chunk
        lock.unlock()
    }

    func finish() -> (Data, Int?) {
        lock.lock()
        defer { lock.unlock() }
        let marker = Data(CurlConfig.statusMarker.utf8)
        guard let range = data.range(of: marker, options: .backwards) else { return (data, nil) }
        let tail = data[range.upperBound...]
        let digits = String(decoding: tail.prefix { $0 >= 0x30 && $0 <= 0x39 }, as: UTF8.self)
        var rest = Data(data[..<range.lowerBound])
        let after = tail.drop { $0 >= 0x30 && $0 <= 0x39 }.drop { $0 == 0x0A }
        rest += after
        return (rest, Int(digits))
    }
}

/// 인증 방식과 용도별 값으로 만든 요청. 값이 들어 있으므로 문자열 출력에 싣지 않는다.
public struct BuiltAPIRequest: Equatable {
    public let method: String
    public let url: String
    public let headers: [(name: String, value: String)]
    /// 터널이 있으면 「host:port:127.0.0.1:로컬포트」.
    public let connectTo: String?
    /// 금고의 값으로 만든 새 비밀(Basic 의 base64). 금고에 없는 바이트라 출력에서 따로 가려야 한다.
    var derivedSecrets: [Data] = []

    public static func == (lhs: BuiltAPIRequest, rhs: BuiltAPIRequest) -> Bool {
        lhs.method == rhs.method && lhs.url == rhs.url && lhs.connectTo == rhs.connectTo
            && lhs.headers.map(\.name) == rhs.headers.map(\.name) && lhs.headers.map(\.value) == rhs.headers.map(\.value)
    }
}

extension BuiltAPIRequest: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String { "BuiltAPIRequest(method: \(method), headers: \(headers.map(\.name)), url: <masked>)" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["request": description]) }
}

/// 요청 조립. 순수 함수다.
public enum APIRequest {
    /// HTTP 메서드: RFC 9110 token 이고 대문자로 맞춘다.
    static func method(_ action: String) throws -> String {
        guard AuthScheme.isToken(action) else { throw AdapterRejection.unsupportedAction(action) }
        return action.uppercased()
    }

    /// 요청 경로 하나. `/` 로 시작하고 `//` 로 시작하지 않는다(절대 주소 · 다른 호스트 거부). 공백 · 제어 문자 · 역슬래시 · `#` 는 받지 않는다.
    static func path(_ arguments: [String]) throws -> String {
        guard arguments.count == 1 else { throw AdapterRejection.badArguments("<메서드> </경로> 형식이다") }
        let path = arguments[0]
        guard path.hasPrefix("/"), !path.hasPrefix("//") else { throw AdapterRejection.outsideTarget }
        let forbidden = CharacterSet.whitespacesAndNewlines.union(.controlCharacters).union(CharacterSet(charactersIn: "\\#"))
        guard path.unicodeScalars.allSatisfy({ !forbidden.contains($0) }) else {
            throw AdapterRejection.badArguments("경로에 공백 · 제어 문자 · \\ · # 를 쓰지 않는다")
        }
        return path
    }

    /// 기본 주소 + 경로. 경로 자리 표시 `{이름}` 는 그 용도의 값(퍼센트 인코딩)으로, 질의는 뒤에 붙이고, 헤더는 그대로 둔다.
    /// 최종 주소의 scheme · host · port 가 기본 주소와 다르면 거부한다.
    public static func build(_ scheme: AuthScheme, method: String, path: String, fields: [ResolvedField],
                             tunnelPort: Int? = nil) throws -> BuiltAPIRequest {
        guard let base = URLComponents(string: scheme.baseURL), let baseScheme = base.scheme?.lowercased(),
              ["http", "https"].contains(baseScheme), let host = base.host, !host.isEmpty else {
            throw AdapterRejection.outsideTarget
        }
        let context = DeliveryContext(fields: fields)
        let origin = "\(baseScheme)://\(base.percentEncodedHost ?? host)" + (base.port.map { ":\($0)" } ?? "")
        var basePath = base.percentEncodedPath
        while basePath.hasSuffix("/") { basePath.removeLast() }
        var requestPath = basePath + path
        var query: [String] = []
        var headers: [(String, String)] = []
        var derived: [Data] = []
        func text(_ purpose: Purpose) throws -> String {
            guard let field = try context.field(purpose) else { throw AdapterRejection.missingField(purpose) }
            guard !field.isFile else { throw AdapterRejection.unsafeValue(purpose) }
            return field.value
        }
        func headerText(_ purpose: Purpose) throws -> String {
            let value = try text(purpose)
            guard value.unicodeScalars.allSatisfy({ !CharacterSet.newlines.union(.controlCharacters).contains($0) }) else {
                throw AdapterRejection.unsafeValue(purpose)
            }
            return value
        }
        for placement in scheme.placements {
            if let password = placement.basicPassword {
                let encoded = try basic(account: try headerText(placement.purpose), accountPurpose: placement.purpose, password: try headerText(password))
                derived.append(Data(encoded.utf8))
                headers.append((placement.name, "Basic " + encoded))
                continue
            }
            let value = try text(placement.purpose)
            switch placement.location {
            case .header:
                headers.append((placement.name, (placement.prefix ?? "") + (try headerText(placement.purpose))))
            case .query:
                query.append("\(percentEncoded(placement.name))=\(percentEncoded(value))")
            case .path:
                let token = "{\(placement.name)}"
                guard requestPath.contains(token) else {
                    throw AdapterRejection.badArguments("경로에 인증 방식의 자리 표시 {\(placement.name)} 가 없다")
                }
                requestPath = requestPath.replacingOccurrences(of: token, with: percentEncoded(value))
            }
        }
        if !query.isEmpty {
            requestPath += (requestPath.contains("?") ? "&" : "?") + query.joined(separator: "&")
        }
        let url = origin + requestPath
        // 조립한 주소가 기본 주소 밖으로 나가지 않았는지 다시 읽어 본다.
        guard let final = URLComponents(string: url) else {
            throw AdapterRejection.badArguments("경로에 주소에 쓸 수 없는 글자가 있다. 퍼센트 인코딩해 넘긴다")
        }
        guard final.scheme?.lowercased() == baseScheme,
              final.host == base.host, final.port == base.port, final.user == nil, final.password == nil else {
            throw AdapterRejection.outsideTarget
        }
        let defaultPort = baseScheme == "https" ? 443 : 80
        let connectTo = tunnelPort.map { "\(base.percentEncodedHost ?? host):\(base.port ?? defaultPort):127.0.0.1:\($0)" }
        return BuiltAPIRequest(method: method, url: url, headers: headers, connectTo: connectTo, derivedSecrets: derived)
    }

    /// RFC 7617 §2: 「계정:암호」를 base64 로. 받는 쪽은 첫 「:」에서 나누므로 계정에 「:」이 있으면 다른 계정으로 읽혀 거부한다.
    static func basic(account: String, accountPurpose: Purpose, password: String) throws -> String {
        guard !account.isEmpty, !account.contains(":") else { throw AdapterRejection.unsafeValue(accountPurpose) }
        return Data("\(account):\(password)".utf8).base64EncodedString()
    }

    /// RFC 3986 unreserved 밖은 모두 인코딩한다. 경로 조각 · 질의 어디에 넣어도 구분자가 되지 않는다.
    static func percentEncoded(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
}

/// curl 설정 파일(`-K`) 문자열. 순수 함수다 (#1485).
/// 값은 큰따옴표로 감싸고 역슬래시 · 큰따옴표를 이스케이프한다. 줄바꿈이 든 값은 설정 줄을 끊어 다른 옵션이 될 수 있어 거부한다.
/// 본문은 값이 아니라 에이전트가 준 것 그대로이고, 줄바꿈 · 탭은 curl 이 푸는 이스케이프(\n \r \t)로 넣는다. UTF-8 텍스트만 받는다.
public enum CurlConfig {
    /// 표준 에러 끝에 쓰는 HTTP 상태 줄의 머리. 어댑터가 떼어 낸다.
    static let statusMarker = "\nnook-http-status:"

    public static func render(_ request: BuiltAPIRequest, body: Data?) throws -> String {
        var lines = [
            "silent",
            "show-error",
            "proto = \"=http,https\"",
            "write-out = \(try quoted("%{stderr}" + statusMarker + "%{http_code}\n", allowNewlines: true))",
        ]
        if request.method == "HEAD" {
            lines.append("head")
        } else {
            lines.append("request = \(try quoted(request.method))")
        }
        lines.append("url = \(try quoted(request.url))")
        for header in request.headers {
            lines.append("header = \(try quoted("\(header.name): \(header.value)"))")
        }
        if let connectTo = request.connectTo {
            lines.append("connect-to = \(try quoted(connectTo))")
        }
        if let body {
            guard let text = String(data: body, encoding: .utf8) else {
                throw AdapterRejection.badArguments("요청 본문은 UTF-8 텍스트만 받는다")
            }
            lines.append("data-binary = \(try quoted(text, allowNewlines: true))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 큰따옴표 문자열. allowNewlines 이면 줄바꿈 · 탭을 이스케이프로 바꾸고, 아니면 줄바꿈이 든 값을 거부한다.
    static func quoted(_ text: String, allowNewlines: Bool = false) throws -> String {
        var escaped = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\\": escaped += "\\\\"
            case "\"": escaped += "\\\""
            case "\n", "\r", "\t":
                guard allowNewlines else { throw AdapterRejection.unsafeValue(.general) }
                escaped += scalar == "\n" ? "\\n" : scalar == "\r" ? "\\r" : "\\t"
            case "\u{0}":
                throw AdapterRejection.unsafeValue(.general)
            default:
                escaped.unicodeScalars.append(scalar)
            }
        }
        return "\"\(escaped)\""
    }
}
