import Foundation

/// API 통신 어댑터 (ADR-0053 「도메인」 어댑터 · 인증 방식, docs/design/secrets.md 「흐름」 에이전트 요청, #1485).
///
/// 동작은 HTTP 메서드이고 인자는 요청 경로 하나다(`nook secrets connect <항목> GET /path`). GET · HEAD 만 읽기, 그 밖은 쓰기다.
/// 시스템 curl 을 `-q -K -` 로 띄우고 설정(url · header · 기타)을 표준 입력으로만 넘긴다. 명령 인자 · 환경 변수에는 값이 없다.
/// 최종 주소는 기본 주소의 scheme · host · port 밖으로 나가지 않는다. 터널이 열려 있으면 그 host:port 로의 연결을
/// 127.0.0.1 의 터널 포트로 돌린다(curl connect-to). 주소는 그대로라 TLS 의 호스트 확인이 깨지지 않는다.
/// 리다이렉트는 따라가지 않는다(값을 실은 요청이 다른 곳으로 가지 않게).
///
/// 인증 방식에 토큰 발급이 있으면(ADR-0059 결정 3) 본 요청 전에 발급 요청을 같은 방식(curl `-q -K -`)으로 보낸다.
/// 발급 응답의 본문 · 헤더는 어댑터 안에서만 읽고 에이전트 출력으로 내보내지 않는다. 꺼낸 토큰은 본 요청의 헤더에 넣고
/// 출력에서 가리며, 어디에도 저장하지 않는다(요청마다 발급).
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
                        completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) throws -> CommandHandle {
        guard let scheme = request.authScheme else { throw AdapterRejection.missingAuthScheme }
        let built = try APIRequest.build(scheme, method: try APIRequest.method(request.action),
                                         path: try APIRequest.path(request.arguments), fields: context.fields,
                                         tunnelPort: context.tunnelPort)
        let config = try CurlConfig.render(built, body: context.body)
        guard let token = scheme.token else {
            return try send(built, config: config, context: context, output: output, completion: completion)
        }
        let issue = try TokenRequest.build(token, baseURL: scheme.baseURL, fields: context.fields, tunnelPort: context.tunnelPort)
        let chain = ChainedHandle()
        let response = ResponseCapture()
        // 발급 출력은 가리지 않는다(secrets 비움). 어댑터 밖으로 나가지 않고, 짧은 값(일반 · 주소)을 가리면 토큰 글자가 바뀐다.
        let launch = CommandLaunch(executable: executable, arguments: ["-q", "-K", "-"], environment: [:],
                                   workingDirectory: context.workingDirectory, secrets: [], standardInput: Data(issue.config.utf8))
        do {
            chain.attach(try runner.start(launch, output: { stream, data in response.append(data, stream: stream) }) { [self] code in
                let issued: String
                switch response.token(exitCode: code, from: token.from) {
                case .failure(let rejection):
                    return completion(chain.isTerminated ? .success(DeliveryOutcome(exitCode: code)) : .failure(rejection))
                case .success(let value):
                    issued = value
                }
                guard !chain.isTerminated else { return completion(.success(DeliveryOutcome(exitCode: code))) }
                do {
                    let authorized = built.adding(header: token.header, value: (token.prefix ?? "") + issued, secret: Data(issued.utf8))
                    chain.attach(try send(authorized, config: try CurlConfig.render(authorized, body: context.body), context: context,
                                          output: output, completion: completion))
                } catch {
                    completion(.failure(AdapterPort.rejection(error)))
                }
            })
        } catch {
            throw AdapterRejection.launchFailed
        }
        return chain
    }

    /// 본 요청. 표준 에러 끝의 HTTP 상태 줄을 떼고, 2xx 면 받아들인 것으로 알린다.
    private func send(_ built: BuiltAPIRequest, config: String, context: DeliveryContext, output: @escaping (AgentOutputStream, Data) -> Void,
                      completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) throws -> CommandHandle {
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
                completion(.success(DeliveryOutcome(exitCode: code, accepted: code == 0 && httpStatus.map { (200..<300).contains($0) } == true)))
            }
        } catch {
            throw AdapterRejection.launchFailed
        }
    }
}

/// 발급 요청과 본 요청을 잇는 손잡이. 끝내면 지금 실행 중인 쪽을 끝내고, 발급 뒤 본 요청을 시작하지 않는다.
private final class ChainedHandle: CommandHandle {
    private let lock = NSLock()
    private var current: CommandHandle?
    private var terminated = false

    var isTerminated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return terminated
    }

    func attach(_ handle: CommandHandle) {
        lock.lock()
        current = handle
        let already = terminated
        lock.unlock()
        if already { handle.terminate() }
    }

    func terminate() {
        lock.lock()
        terminated = true
        let handle = current
        lock.unlock()
        handle?.terminate()
    }
}

/// 발급 응답을 모은다. 표준 출력은 응답(헤더를 받을 때는 헤더 + 본문), 표준 에러는 curl 오류와 HTTP 상태 줄이다.
/// 어댑터 밖으로 내보내지 않는다. 상한을 넘으면 토큰을 꺼내지 않는다.
private final class ResponseCapture {
    private let lock = NSLock()
    private var body = Data()
    private var overflow = false
    private let status = StatusCapture()

    static let limit = 1 << 20

    func append(_ chunk: Data, stream: AgentOutputStream) {
        guard stream == .standardOutput else { return status.append(chunk) }
        lock.lock()
        if body.count + chunk.count > Self.limit { overflow = true } else { body += chunk }
        lock.unlock()
    }

    /// 2xx 이고 정한 자리에서 문자열 토큰을 꺼냈을 때만 성공이다. 사유에는 HTTP 상태 · 종료 코드만 싣는다.
    func token(exitCode: Int32, from source: AuthScheme.TokenSource) -> Result<String, AdapterRejection> {
        let (_, httpStatus) = status.finish()
        guard let httpStatus else { return .failure(.tokenIssueFailed("curl 종료 코드 \(exitCode)")) }
        guard exitCode == 0, (200..<300).contains(httpStatus) else { return .failure(.tokenIssueFailed("HTTP \(httpStatus)")) }
        lock.lock()
        let data = body
        let tooLarge = overflow
        lock.unlock()
        let missing = AdapterRejection.tokenIssueFailed("HTTP \(httpStatus), 응답의 정한 자리에 토큰이 없다")
        guard !tooLarge, let token = TokenRequest.token(in: data, from: source), !token.isEmpty, AuthScheme.isHeaderText(token) else {
            return .failure(missing)
        }
        return .success(token)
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
    /// 금고의 값으로 만든 새 비밀(Basic 의 base64 · 발급한 토큰). 금고에 없는 바이트라 출력에서 따로 가려야 한다.
    var derivedSecrets: [Data] = []

    /// 헤더 하나와 그 값의 가릴 바이트를 더한 요청.
    func adding(header name: String, value: String, secret: Data) -> BuiltAPIRequest {
        BuiltAPIRequest(method: method, url: url, headers: headers + [(name, value)], connectTo: connectTo,
                        derivedSecrets: derivedSecrets + [secret])
    }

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
    /// 경로 뒤에 `--` 로 시작하는 인자가 오면 항목 이름 뒤에 둔 옵션이다. 항목 뒤는 모두 동작과 인자로 읽으므로 옮길 자리를 알린다(ADR-0059 결정 2).
    static func path(_ arguments: [String]) throws -> String {
        if arguments.dropFirst().contains(where: { $0.hasPrefix("--") }) {
            throw AdapterRejection.badArguments(misplacedOption)
        }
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

    static let misplacedOption = "옵션(--auth-scheme · --body)은 항목 이름 앞에 둔다: nook secrets connect [옵션] <항목> <메서드> </경로>"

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

/// 토큰 발급 요청 조립과 응답에서 토큰 꺼내기 (ADR-0059 결정 3). 순수 함수다.
public enum TokenRequest {
    /// 발급 요청의 curl 설정. 본문 틀의 자리 표시에 그 용도의 값을 JSON 이스케이프해 넣고 Content-Type 을 JSON 으로 둔다.
    struct Built {
        let request: BuiltAPIRequest
        let config: String
    }

    /// 터널은 발급 주소가 기본 주소와 같은 scheme · host · port 일 때만 쓴다. 터널은 기본 주소의 host:port 하나만
    /// 로컬 포트로 잇는다. 같은 곳의 발급 주소는 터널 없이는 닿지 않고, 다른 호스트(외부 인증 서비스)는 터널이 잇지 않는다.
    static func build(_ token: AuthScheme.TokenIssue, baseURL: String, fields: [ResolvedField], tunnelPort: Int?) throws -> Built {
        guard let target = URLComponents(string: token.url), let scheme = target.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = target.host, !host.isEmpty, target.user == nil, target.password == nil else {
            throw AdapterRejection.outsideTarget
        }
        let context = DeliveryContext(fields: fields)
        let body = try TokenTemplate.filled(token.body) { name in
            guard let purpose = Purpose(rawValue: name) else { throw AdapterRejection.badArguments("본문 틀의 자리 표시 {{\(name)}} 가 용도가 아니다") }
            guard let field = try context.field(purpose) else { throw AdapterRejection.missingField(purpose) }
            guard !field.isFile else { throw AdapterRejection.unsafeValue(purpose) }
            return field.value
        }
        var connectTo: String?
        if let tunnelPort, let base = URLComponents(string: baseURL), base.scheme?.lowercased() == scheme, base.host == target.host,
           base.port == target.port {
            let defaultPort = scheme == "https" ? 443 : 80
            connectTo = "\(target.percentEncodedHost ?? host):\(target.port ?? defaultPort):127.0.0.1:\(tunnelPort)"
        }
        let request = BuiltAPIRequest(method: token.effectiveMethod, url: token.url,
                                      headers: [("Content-Type", "application/json")], connectTo: connectTo)
        let config = try CurlConfig.render(request, body: Data(body.utf8), includeHeaders: token.from.responseHeader != nil)
        return Built(request: request, config: config)
    }

    /// 발급 응답(헤더를 받았으면 헤더 + 본문)에서 토큰 문자열을 꺼낸다. 없으면 nil.
    static func token(in response: Data, from source: AuthScheme.TokenSource) -> String? {
        if let header = source.responseHeader {
            return headerValue(header, in: response)
        }
        guard let pointer = source.jsonPointer,
              let document = try? JSONSerialization.jsonObject(with: response, options: [.fragmentsAllowed]) else { return nil }
        return JSONPointer.resolve(pointer, in: document) as? String
    }

    /// curl include 출력의 마지막 응답 헤더 묶음(1xx 중간 응답은 건너뜀)에서 이름이 같은 첫 헤더 값. 이름은 대소문자를 가리지 않는다.
    static func headerValue(_ name: String, in response: Data) -> String? {
        var rest = response[...]
        var final: [Substring] = []
        while rest.starts(with: Data("HTTP/".utf8)) {
            let separator = rest.range(of: Data("\r\n\r\n".utf8)) ?? rest.range(of: Data("\n\n".utf8))
            let block = String(decoding: separator.map { rest[..<$0.lowerBound] } ?? rest, as: UTF8.self)
            let lines = block.split(omittingEmptySubsequences: true, whereSeparator: { $0 == "\r\n" || $0 == "\n" || $0 == "\r" })
            let code = lines.first.flatMap { $0.split(separator: " ").dropFirst().first }.flatMap { Int($0) } ?? 0
            final = Array(lines.dropFirst())
            guard let separator, (100..<200).contains(code) else { break }
            rest = rest[separator.upperBound...]
        }
        for line in final {
            guard let colon = line.firstIndex(of: ":") else { continue }
            if line[..<colon].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(name) == .orderedSame {
                return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }
}

/// curl 설정 파일(`-K`) 문자열. 순수 함수다 (#1485).
/// 값은 큰따옴표로 감싸고 역슬래시 · 큰따옴표를 이스케이프한다. 줄바꿈이 든 값은 설정 줄을 끊어 다른 옵션이 될 수 있어 거부한다.
/// 본문은 값이 아니라 에이전트가 준 것 그대로이고, 줄바꿈 · 탭은 curl 이 푸는 이스케이프(\n \r \t)로 넣는다. UTF-8 텍스트만 받는다.
public enum CurlConfig {
    /// 표준 에러 끝에 쓰는 HTTP 상태 줄의 머리. 어댑터가 떼어 낸다.
    static let statusMarker = "\nnook-http-status:"

    /// includeHeaders 이면 응답 헤더를 본문 앞에 함께 쓴다(토큰 발급이 응답 헤더에서 토큰을 꺼낼 때).
    public static func render(_ request: BuiltAPIRequest, body: Data?, includeHeaders: Bool = false) throws -> String {
        var lines = [
            "silent",
            "show-error",
            // 경로 · 질의의 [ ] { } 를 curl 의 URL 글로빙(범위 확장)으로 읽지 않는다. 질의에 대괄호를 쓰는 API(?tree=jobs[name])가 「bad range」로 실패했다 (#1537).
            "globoff",
            "proto = \"=http,https\"",
            "write-out = \(try quoted("%{stderr}" + statusMarker + "%{http_code}\n", allowNewlines: true))",
        ]
        if includeHeaders { lines.append("include") }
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
