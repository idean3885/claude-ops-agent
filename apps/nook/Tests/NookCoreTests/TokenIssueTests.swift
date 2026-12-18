import XCTest
@testable import NookCore

/// 토큰 발급이 있는 인증 방식 (ADR-0059 결정 3, docs/design/secrets.md 「흐름」 에이전트 요청).
/// 실제 진입점(AuthScheme 디코드 · validate, AgentService.connect → AdapterPort → APIAdapter)을 차례로 답하는 가짜 실행기로 돌린다. 네트워크는 쓰지 않는다.
final class TokenIssueTests: XCTestCase {
    private let clock = TestClock()
    private var directory: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nook-token-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = URL(fileURLWithPath: realPath(base.path))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: 준비

    /// 값에 큰따옴표 · 역슬래시를 넣어 본문 틀 이스케이프를 본다.
    private let account = #"de"plo\y"#
    private let secret = fixtureValue(31)
    private let issued = "tok-1a2b3c"
    private let body = #"{"auth":{"tenantId":"t-1","passwordCredentials":{"username":"{{account}}","password":"{{secret}}"}}}"#

    private func token(from source: AuthScheme.TokenSource = .init(jsonPointer: "/access/token/id"),
                       url: String = "https://auth.example.com/v2.0/tokens", prefix: String? = nil) -> AuthScheme.TokenIssue {
        AuthScheme.TokenIssue(url: url, body: body, from: source, header: "X-Auth-Token", prefix: prefix)
    }

    private func scheme(_ token: AuthScheme.TokenIssue? = nil, placements: [AuthScheme.Placement] = []) -> AuthScheme {
        AuthScheme(baseURL: "https://api.example.com/v1", placements: placements, token: token ?? self.token())
    }

    private func item(_ scheme: AuthScheme?) -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "cloud", destination: .none, fields: [], inputOrder: [],
                                              authScheme: scheme))
        draft.addText("계정", account, isSecret: false, purpose: .account)
        draft.addText("암호", secret, purpose: .secret)
        return draft
    }

    private struct Fixture {
        let vault: FakeAgentVault
        let runner: SequenceRunner
        let events: RecordedEvents
        let service: AgentService
    }

    private func makeService(_ draft: ItemDraft) throws -> Fixture {
        let vault = FakeAgentVault(contents: try vaultContents(draft), isOpen: true)
        let runner = SequenceRunner()
        let events = RecordedEvents()
        let port = AdapterPort(adapters: [APIAdapter(runner: runner)], verifier: FakeVerifier(), schedule: { $0() })
        let service = AgentService(vault: vault, port: port, events: events,
                                   originals: RemainingOriginals(url: directory.appendingPathComponent("remaining.json")),
                                   now: { [clock] in clock.now })
        return Fixture(vault: vault, runner: runner, events: events, service: service)
    }

    private final class Collected {
        var data = Data()
        var text: String { String(decoding: data, as: UTF8.self) }
    }

    @discardableResult
    private func connect(_ fixture: Fixture, arguments: [String] = ["/servers"], proposal: AuthScheme? = nil,
                         output: Collected = Collected()) -> Result<Int32, AgentService.Denial>? {
        var result: Result<Int32, AgentService.Denial>?
        fixture.service.connect(AgentConnectRequest(item: "dev/cloud", action: "GET", arguments: arguments, authScheme: proposal,
                                                    workingDirectory: directory.path),
                                callerPID: 7, output: { output.data += $1 }, completion: { result = $0 })
        return result
    }

    private func config(_ launch: CommandLaunch) -> String {
        String(decoding: launch.standardInput ?? Data(), as: UTF8.self)
    }

    private func jsonResponse(_ token: String) -> Data {
        Data(#"{"access":{"token":{"id":"\#(token)","expires":"2026-12-19"}}}"#.utf8)
    }

    // MARK: 인증 방식 (저장 전 검사 · 호환)

    // 상황: 에이전트가 토큰 발급이 든 인증 방식을 제안하거나, 이전 금고 · 이전 버전이 만든 인증 방식(token 키 없음)을 읽는다.
    // 기대: token 은 없어도 되는 키라 이전 것은 nil 로 읽고, 토큰이 없는 인증 방식을 쓸 때 token 키를 싣지 않는다(이전 버전이 그대로 읽는다).
    // 사용법 예시의 토큰 발급 인증 방식은 계정 · 시크릿 항목에서 검사를 통과한다.
    func test_토큰_발급은_없어도_되는_키이고_예시는_검사를_통과한다() throws {
        let previous = #"{"baseURL":"https://api.example.com","placements":[{"purpose":"appKey","location":"header","name":"X-App-Key"}]}"#
        let decoded = try JSONDecoder().decode(AuthScheme.self, from: Data(previous.utf8))
        XCTAssertNil(decoded.token)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self).contains("token"))

        let example = try JSONDecoder().decode(AuthScheme.self, from: Data(AgentCommandLine.tokenExample.utf8))
        XCTAssertEqual(example.token?.from, .init(jsonPointer: "/access/token/id"))
        XCTAssertEqual(example.token?.effectiveMethod, "POST")
        XCTAssertNoThrow(try example.validate(purposes: [.account, .secret]))
        XCTAssertEqual(try JSONDecoder().decode(AuthScheme.self, from: try JSONEncoder().encode(example)), example)
    }

    // 상황: 토큰 발급만으로 인증하는 대상(자리 없음)과, 자리도 토큰도 없는 인증 방식.
    // 기대: 토큰 발급이 있으면 자리가 없어도 되고, 둘 다 없으면 거부한다. 자리를 강제하면 발급에 쓴 암호를 본 요청에도 싣게 된다.
    func test_토큰_발급이_있으면_자리가_없어도_된다() throws {
        XCTAssertNoThrow(try scheme().validate(purposes: [.account, .secret]))
        XCTAssertThrowsError(try AuthScheme(baseURL: "https://api.example.com", placements: []).validate(purposes: [.account])) {
            XCTAssertEqual($0 as? AuthScheme.Rejection, .noPlacements)
        }
    }

    // 상황: 사람 · 에이전트가 틀린 토큰 발급을 넣는다.
    // 기대: 주소 · 메서드 · 헤더 이름 · 토큰 위치 · 자리 표시 · 본문 JSON 이 틀리면 저장 전에 거부한다. 저장되면 요청마다 발급이 실패하거나
    // 값이 엉뚱한 곳 · 엉뚱한 자리로 간다.
    func test_틀린_토큰_발급은_저장하지_않는다() {
        let purposes: [Purpose] = [.account, .secret]
        func rejection(_ change: (inout AuthScheme.TokenIssue) -> Void, placements: [AuthScheme.Placement] = [],
                       purposes: [Purpose] = purposes) -> AuthScheme.Rejection? {
            var token = token()
            change(&token)
            do {
                try AuthScheme(baseURL: "https://api.example.com", placements: placements, token: token).validate(purposes: purposes)
                return nil
            } catch {
                return error as? AuthScheme.Rejection
            }
        }
        XCTAssertNil(rejection { _ in })
        XCTAssertEqual(rejection { $0.url = "auth.example.com/tokens" }, .invalidTokenRequest)
        XCTAssertEqual(rejection { $0.url = "ftp://auth.example.com/tokens" }, .invalidTokenRequest)
        XCTAssertEqual(rejection { $0.method = "PO ST" }, .invalidTokenRequest)
        XCTAssertEqual(rejection { $0.header = "X Auth" }, .invalidHeaderName)
        XCTAssertEqual(rejection { $0.prefix = "Bearer\n" }, .invalidPrefix)
        XCTAssertEqual(rejection({ $0.header = "x-auth-token" }, placements: [.init(purpose: .secret, location: .header, name: "X-Auth-Token")]),
                       .duplicatePlacement)
        XCTAssertEqual(rejection { $0.from = .init() }, .invalidTokenSource)
        XCTAssertEqual(rejection { $0.from = .init(jsonPointer: "/a", responseHeader: "X-Subject-Token") }, .invalidTokenSource)
        XCTAssertEqual(rejection { $0.from = .init(jsonPointer: "access/token") }, .invalidTokenSource)
        XCTAssertEqual(rejection { $0.from = .init(jsonPointer: "/a~2b") }, .invalidTokenSource)
        XCTAssertEqual(rejection { $0.from = .init(responseHeader: "X Subject") }, .invalidTokenSource)
        XCTAssertNil(rejection { $0.from = .init(responseHeader: "X-Subject-Token") })
        XCTAssertEqual(rejection { $0.body = #"{"user":"{{username}}"}"# }, .unknownPlaceholder)
        XCTAssertEqual(rejection({ _ in }, purposes: [.account]), .unknownPurpose)
        XCTAssertEqual(rejection({ _ in }, purposes: [.account, .secret, .secret]), .ambiguousPurpose)
        XCTAssertEqual(rejection { $0.body = #"{"password": {{secret}} }"# }, .invalidTokenBody)
        XCTAssertEqual(rejection { $0.body = "not json" }, .invalidTokenBody)
    }

    // 값에 큰따옴표 · 역슬래시 · 줄바꿈이 있어도 본문 틀에 넣은 결과는 JSON 이고, 읽으면 원래 값이다.
    // 이스케이프하지 않으면 값이 본문 구조를 깨거나(발급 실패) 다른 키를 만든다.
    func test_본문_틀의_자리_표시는_값을_JSON_문자열로_이스케이프해_넣는다() throws {
        let values = ["account": account, "secret": "line1\nline2\t\u{1}end"]
        let filled = TokenTemplate.filled(body) { values[$0]! }
        let parsed = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(filled.utf8)) as? [String: Any])
        let credentials = try XCTUnwrap((parsed["auth"] as? [String: Any])?["passwordCredentials"] as? [String: String])
        XCTAssertEqual(credentials["username"], account)
        XCTAssertEqual(credentials["password"], values["secret"])
        XCTAssertTrue(filled.contains(#""username":"de\"plo\\y""#), filled)
    }

    // RFC 6901 의 예(§5)대로 위치를 읽는다. 「~1」은 「/」, 「~0」은 「~」이고, 배열은 0 으로 시작하는 색인을 받지 않는다.
    func test_JSON_위치는_RFC_6901_대로_읽는다() throws {
        let document = try JSONSerialization.jsonObject(with: Data(#"{"foo":["bar","baz"],"a/b":1,"m~n":8,"":0}"#.utf8))
        XCTAssertEqual(JSONPointer.resolve("/foo/0", in: document) as? String, "bar")
        XCTAssertEqual(JSONPointer.resolve("/a~1b", in: document) as? Int, 1)
        XCTAssertEqual(JSONPointer.resolve("/m~0n", in: document) as? Int, 8)
        XCTAssertEqual(JSONPointer.resolve("/", in: document) as? Int, 0)
        XCTAssertNil(JSONPointer.resolve("/foo/01", in: document))
        XCTAssertNil(JSONPointer.resolve("/foo/2", in: document))
        XCTAssertNil(JSONPointer.resolve("/missing", in: document))
    }

    // MARK: 전달

    // 상황: 토큰 발급이 있는 API 항목으로 에이전트가 GET 을 부른다.
    // 기대: 발급 요청(발급 주소 · POST · JSON 본문 · 값은 표준 입력의 설정에만) → 본 요청(꺼낸 토큰을 정한 헤더에) 순서로 두 번 실행한다.
    // 발급 응답은 에이전트 출력에 나가지 않고, 토큰은 본 요청 출력에서 가린다. 토큰이 새거나 순서가 바뀌면 대상이 거부하거나 토큰이 대화에 남는다.
    func test_발급_요청을_먼저_보내고_꺼낸_토큰을_본_요청_헤더에_넣는다() throws {
        let fixture = try makeService(item(scheme(token(prefix: "Bearer "))))
        fixture.runner.steps = [.init(output: jsonResponse(issued), httpStatus: 201), .init(output: Data("servers".utf8))]
        let output = Collected()
        guard case .success(0)? = connect(fixture, output: output) else { return XCTFail() }

        XCTAssertEqual(fixture.runner.launches.count, 2)
        let (issue, main) = (fixture.runner.launches[0], fixture.runner.launches[1])
        for launch in [issue, main] {
            XCTAssertEqual(launch.executable, APIAdapter.defaultExecutable)
            XCTAssertEqual(launch.arguments, ["-q", "-K", "-"])
            XCTAssertEqual(launch.environment, [:])
            for value in [account, secret, issued] {
                XCTAssertFalse(launch.arguments.joined().contains(value))
            }
        }
        let issueConfig = config(issue)
        XCTAssertTrue(issueConfig.contains(#"url = "https://auth.example.com/v2.0/tokens""#), issueConfig)
        XCTAssertTrue(issueConfig.contains(#"request = "POST""#), issueConfig)
        XCTAssertTrue(issueConfig.contains(#"header = "Content-Type: application/json""#), issueConfig)
        XCTAssertFalse(issueConfig.contains("location"), "리다이렉트를 따르지 않는다")
        let filled = TokenTemplate.filled(body) { ["account": account, "secret": secret][$0]! }
        XCTAssertTrue(issueConfig.contains("data-binary = " + (try CurlConfig.quoted(filled, allowNewlines: true))), issueConfig)

        let mainConfig = config(main)
        XCTAssertTrue(mainConfig.contains(#"url = "https://api.example.com/v1/servers""#), mainConfig)
        XCTAssertTrue(mainConfig.contains(#"header = "X-Auth-Token: Bearer \#(issued)""#), mainConfig)
        XCTAssertFalse(mainConfig.contains(secret), "발급에 쓴 암호는 본 요청에 싣지 않는다")
        XCTAssertTrue(main.secrets.contains(Data(issued.utf8)), "토큰은 본 요청 출력에서 가린다")
        XCTAssertEqual(output.text, "servers")
        XCTAssertFalse(output.text.contains("access"), "발급 응답은 에이전트 출력으로 나가지 않는다")
        XCTAssertEqual(fixture.events.finished.map(\.exitCode), [0])
    }

    // 상황: 발급 응답이 토큰을 본문이 아니라 응답 헤더(X-Subject-Token)로 준다. 앞에 100 Continue 가 붙는다.
    // 기대: 발급 요청이 헤더를 함께 받고(include), 마지막 응답의 그 헤더(대소문자 무관)에서 토큰을 꺼낸다.
    func test_응답_헤더에서_토큰을_꺼낸다() throws {
        let fixture = try makeService(item(scheme(token(from: .init(responseHeader: "X-Subject-Token")))))
        let response = "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 201 Created\r\nContent-Type: application/json\r\nx-subject-token:  \(issued) \r\n\r\n{\"token\":{}}"
        fixture.runner.steps = [.init(output: Data(response.utf8), httpStatus: 201), .init()]
        guard case .success(0)? = connect(fixture) else { return XCTFail() }
        XCTAssertTrue(config(fixture.runner.launches[0]).contains("\ninclude\n"))
        XCTAssertTrue(config(fixture.runner.launches[1]).contains(#"header = "X-Auth-Token: \#(issued)""#))
    }

    // 상황: 발급이 2xx 가 아니거나(암호 틀림), 2xx 인데 정한 자리에 토큰이 없거나, curl 이 대상에 닿지 못한다.
    // 기대: 본 요청을 보내지 않고 「토큰 발급 실패」로 거부한다. 사유에는 HTTP 상태 · 종료 코드만 있고 응답 본문 · 값은 없다.
    // 토큰 없이 본 요청을 보내면 실패 원인이 가려지고, 응답 본문을 실으면 대상이 돌려준 값이 대화에 남는다.
    func test_발급이_실패하면_본_요청을_보내지_않고_거부한다() throws {
        // 401 응답에도 토큰 모양의 값이 있을 수 있다(오류 본문이 이전 토큰을 돌려주는 대상). 상태를 보지 않으면 그 값으로 본 요청이 나간다.
        let cases: [(SequenceRunner.Step, String)] = [
            (.init(output: jsonResponse("expired-\(fixtureValue(31))"), httpStatus: 401), "HTTP 401"),
            (.init(output: Data(#"{"access":{}}"#.utf8), httpStatus: 200), "HTTP 200, 응답의 정한 자리에 토큰이 없다"),
            (.init(output: Data(#"{"access":{"token":{"id":7}}}"#.utf8), httpStatus: 200), "HTTP 200, 응답의 정한 자리에 토큰이 없다"),
            (.init(exitCode: 6, httpStatus: nil), "curl 종료 코드 6"),
        ]
        for (step, detail) in cases {
            let fixture = try makeService(item(scheme()))
            fixture.runner.steps = [step, .init()]
            let output = Collected()
            guard case .failure(let denial)? = connect(fixture, output: output) else { return XCTFail(detail) }
            XCTAssertEqual(denial.code, .tokenIssueFailed, detail)
            XCTAssertEqual(denial.message, "토큰 발급 실패: \(detail)")
            XCTAssertFalse(denial.message.contains(secret) || denial.message.contains("error"), denial.message)
            XCTAssertEqual(fixture.runner.launches.count, 1, detail)
            XCTAssertEqual(output.data, Data(), detail)
            XCTAssertEqual(fixture.events.denied.map(\.reason), ["token-issue-failed"], detail)
        }
    }

    // 상황: 인증 방식이 없는 항목의 첫 요청에 에이전트가 토큰 발급이 든 인증 방식을 제안한다.
    // 기대: 기존 제안 흐름 그대로, 본 요청이 2xx 면 사람이 Touch ID 로 확인할 때 저장한다. 확인 문구에 발급 주소가 보인다.
    // 사람이 주소를 보지 못하면 암호가 가는 곳을 확인하지 못한 채 저장된다(ADR-0059 남는 위험).
    func test_토큰_발급이_든_제안도_성공_뒤_사람이_확인해_저장한다() throws {
        let fixture = try makeService(item(nil))
        fixture.runner.steps = [.init(output: jsonResponse(issued)), .init()]
        let proposal = scheme()
        guard case .success(0)? = connect(fixture, proposal: proposal) else { return XCTFail() }
        XCTAssertEqual(fixture.vault.contents.visibleItems[0].authScheme, proposal)
        XCTAssertEqual(fixture.vault.confirmReasons.count, 1)
        XCTAssertTrue(fixture.vault.confirmReasons[0].contains("토큰 발급 POST https://auth.example.com/v2.0/tokens → X-Auth-Token"),
                      fixture.vault.confirmReasons[0])
    }

    // 상황: 발급 요청이 도는 동안 에이전트가 끊는다(Ctrl-C). 발급은 끊김 신호가 닿기 전에 성공(종료 코드 0)으로 끝났다.
    // 기대: 토큰을 받았어도 본 요청을 시작하지 않는다. 끊은 뒤 본 요청이 나가면 에이전트가 멈춘 요청이 대상에 닿는다.
    func test_발급_중에_끊으면_본_요청을_보내지_않는다() throws {
        let fixture = try makeService(item(scheme()))
        fixture.runner.steps = [.init(output: jsonResponse(issued), holds: true), .init()]
        var result: Result<Int32, AgentService.Denial>?
        let handle = fixture.service.connect(AgentConnectRequest(item: "dev/cloud", action: "GET", arguments: ["/servers"],
                                                                 workingDirectory: directory.path),
                                             callerPID: 7, output: { _, _ in }, completion: { result = $0 })
        XCTAssertEqual(fixture.runner.launches.count, 1)
        handle?.terminate()
        fixture.runner.release(exitCode: 0)
        XCTAssertEqual(fixture.runner.launches.count, 1)
        guard case .success(0)? = result else { return XCTFail("\(String(describing: result))") }
    }

    // 상황: 발급 요청이 도는 동안 에이전트가 끊고, 끊김 신호로 발급 요청이 0 이 아닌 코드(SIGTERM 143)로 끝난다.
    // 기대: 「토큰 발급 실패」로 거부하지 않고 발급 요청의 종료 코드로 끝낸다. 본 요청은 보내지 않는다.
    // 끊은 쪽의 중단을 발급 실패로 적으면 대상 · 암호에 문제가 없는데도 거부 사유가 남아 원인을 잘못 짚게 된다.
    func test_발급_중에_끊어_발급이_실패해도_거부가_아니라_종료_코드로_끝낸다() throws {
        let fixture = try makeService(item(scheme()))
        fixture.runner.steps = [.init(holds: true), .init()]
        var result: Result<Int32, AgentService.Denial>?
        let handle = fixture.service.connect(AgentConnectRequest(item: "dev/cloud", action: "GET", arguments: ["/servers"],
                                                                 workingDirectory: directory.path),
                                             callerPID: 7, output: { _, _ in }, completion: { result = $0 })
        handle?.terminate()
        fixture.runner.release(exitCode: 143)
        XCTAssertEqual(fixture.runner.launches.count, 1)
        guard case .success(143)? = result else { return XCTFail("\(String(describing: result))") }
        XCTAssertEqual(fixture.events.denied.map(\.reason), [])
    }

    // 터널 너머 API: 발급 주소가 기본 주소와 같은 곳이면 발급도 터널로 보내고, 다른 호스트(외부 인증 서비스)면 터널을 쓰지 않는다.
    // 터널은 기본 주소의 host:port 하나만 잇는다. 같은 곳을 터널 없이 보내면 닿지 않고, 다른 호스트를 터널로 돌리면 엉뚱한 서버로 간다.
    func test_터널은_발급_주소가_기본_주소와_같은_곳일_때만_쓴다() throws {
        let contents = try vaultContents(item(nil))
        let resolved = try contents.resolvedFields(of: contents.visibleItems[0])
        let same = try TokenRequest.build(token(url: "https://api.example.com/identity/tokens"), baseURL: "https://api.example.com/v1",
                                          fields: resolved, tunnelPort: 40001)
        XCTAssertEqual(same.request.connectTo, "api.example.com:443:127.0.0.1:40001")
        XCTAssertTrue(same.config.contains(#"connect-to = "api.example.com:443:127.0.0.1:40001""#))
        let other = try TokenRequest.build(token(), baseURL: "https://api.example.com/v1", fields: resolved, tunnelPort: 40001)
        XCTAssertNil(other.request.connectTo)
        XCTAssertFalse(other.config.contains("connect-to"))
        let otherPort = try TokenRequest.build(token(url: "https://api.example.com:8443/tokens"), baseURL: "https://api.example.com/v1",
                                               fields: resolved, tunnelPort: 40001)
        XCTAssertNil(otherPort.request.connectTo)

        // 어댑터가 연 터널 포트를 발급 요청에 넘기는지 어댑터 진입점(deliver)으로 본다. 넘기지 않으면 같은 곳의 발급이 터널 밖으로 나가 닿지 않는다.
        let tunneled = scheme(token(url: "https://api.example.com/identity/tokens"))
        let runner = SequenceRunner()
        runner.steps = [.init(output: jsonResponse(issued)), .init()]
        let request = DeliveryRequest(item: VaultItem(environment: "dev", name: "cloud", destination: .none, fields: [], inputOrder: [],
                                                      authScheme: tunneled),
                                      adapter: .api, action: "GET", arguments: ["/servers"])
        _ = try APIAdapter(runner: runner).deliver(request, context: DeliveryContext(fields: resolved, tunnelPort: 40001),
                                                   output: { _, _ in }, completion: { _ in })
        XCTAssertEqual(runner.launches.count, 2)
        for launch in runner.launches {
            XCTAssertTrue(config(launch).contains(#"connect-to = "api.example.com:443:127.0.0.1:40001""#), config(launch))
        }
    }

    // MARK: 편집 화면

    // 상황: 사람이 토큰 발급이 든 인증 방식의 항목을 편집 화면으로 열어 메모만 고쳐 저장한다.
    // 기대: 토큰 발급이 그대로 남고 인증 방식이 바뀐 것으로 보지 않는다(Touch ID 를 다시 묻지 않음). 「지우기」로 인증 방식을 지우면 함께 사라진다.
    // 편집 화면에 토큰 발급 입력이 없어 저장 때 빠지면, 사람이 확인해 저장한 발급이 조용히 사라져 다음 요청부터 실패한다.
    func test_편집_화면으로_저장해도_토큰_발급이_남는다() throws {
        let draft = item(scheme())
        let contents = try vaultContents(draft)
        var form = RegisterForm.replacing(contents.visibleItems[0], in: contents)
        XCTAssertEqual(form.authSchemeDraft?.token, token())
        form.memo = "메모"
        XCTAssertFalse(form.authSchemeChanged)
        XCTAssertEqual(try form.build().item.authScheme, scheme())

        form.authSchemeDraft?.placements.append(.init(purpose: .secret, location: .header, name: "X-Extra"))
        XCTAssertTrue(form.authSchemeChanged)
        XCTAssertEqual(try form.build().item.authScheme?.token, token())

        form.authSchemeDraft = nil
        XCTAssertNil(try form.build().item.authScheme)

        let overview = ItemOverview.make(contents.visibleItems[0], in: contents, at: clock.now)
        XCTAssertEqual(overview.authScheme, "인증 방식 있음")
    }
}

/// 차례대로 답하는 실행기. 실행마다 정해 둔 표준 출력 · HTTP 상태 · 종료 코드로 끝난다. holds 면 release 까지 끝내지 않는다.
final class SequenceRunner: CommandRunning {
    struct Step {
        var output = Data()
        var exitCode: Int32 = 0
        var httpStatus: Int? = 200
        var holds = false
    }

    var steps: [Step] = []
    private(set) var launches: [CommandLaunch] = []
    private var held: ((Int32) -> Void)?

    private final class Handle: CommandHandle {
        func terminate() {}
    }

    func start(_ launch: CommandLaunch, output: @escaping (AgentOutputStream, Data) -> Void,
               completion: @escaping (Int32) -> Void) throws -> CommandHandle {
        let step = launches.count < steps.count ? steps[launches.count] : Step()
        launches.append(launch)
        if !step.output.isEmpty { output(.standardOutput, step.output) }
        if let status = step.httpStatus { output(.standardError, Data("\(CurlConfig.statusMarker)\(status)\n".utf8)) }
        if step.holds {
            held = completion
        } else {
            completion(step.exitCode)
        }
        return Handle()
    }

    func release(exitCode: Int32) {
        held?(exitCode)
        held = nil
    }
}
