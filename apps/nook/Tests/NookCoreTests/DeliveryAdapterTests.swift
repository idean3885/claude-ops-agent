import XCTest
@testable import NookCore

/// 어댑터 안의 순수 조립(curl 설정 · 요청 주소 · ssh 설정 · 타이핑 단계)과 금고 호환 (#1485).
final class DeliveryAdapterTests: XCTestCase {
    private func field(_ purpose: Purpose, _ value: String, name: String? = nil) -> ResolvedField {
        let stored = VaultValue.text(value, isSecret: true)
        return ResolvedField(field: VaultItem.Field(name: name ?? purpose.rawValue, purpose: purpose, valueID: stored.id), stored: stored)
    }

    // MARK: curl 설정

    // 상황: 값에 큰따옴표 · 역슬래시가 있다.
    // 기대: 설정 문자열 안에서 이스케이프되어 값 그대로 전달된다. 이스케이프하지 않으면 설정 줄이 깨져 다른 옵션이 된다.
    func test_curl_설정은_따옴표와_역슬래시를_이스케이프한다() throws {
        XCTAssertEqual(try CurlConfig.quoted(#"a"b\c"#), #""a\"b\\c""#)
    }

    // 상황: 응답을 줄이는 질의에 대괄호를 쓴다(`?tree=jobs[name]`).
    // 기대: curl 이 대괄호를 URL 글로빙(범위 확장)으로 읽지 않게 설정에 globoff 를 둔다. 없으면 실제 curl 이 「bad range」로 실패한다 (#1537 실측).
    func test_curl_설정은_URL_글로빙을_끈다() throws {
        let scheme = AuthScheme(baseURL: "https://api.example.com", placements: [.init(purpose: .secret, location: .header, name: "X-Key")])
        let built = try APIRequest.build(scheme, method: "GET", path: "/api/json?tree=jobs[name]",
                                         fields: [field(.secret, "v")])
        let lines = try CurlConfig.render(built, body: nil).split(separator: "\n").map(String.init)
        XCTAssertTrue(lines.contains("globoff"), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains(#"url = "https://api.example.com/api/json?tree=jobs[name]""#), lines.joined(separator: "\n"))
    }

    // 상황: 헤더로 갈 값에 줄바꿈이 있다.
    // 기대: 거부한다. 줄바꿈이 설정에 들어가면 값이 다음 줄의 curl 옵션(예: 다른 url · output)이 된다.
    func test_줄바꿈이_든_값은_설정에_넣지_않는다() {
        XCTAssertThrowsError(try CurlConfig.quoted("a\nurl = \"http://evil\"")) {
            XCTAssertEqual($0 as? AdapterRejection, .unsafeValue(.general))
        }
        let scheme = AuthScheme(baseURL: "https://api.example.com", placements: [.init(purpose: .secret, location: .header, name: "X-Key")])
        XCTAssertThrowsError(try APIRequest.build(scheme, method: "GET", path: "/", fields: [field(.secret, "a\r\nX-Other: 1")])) {
            XCTAssertEqual($0 as? AdapterRejection, .unsafeValue(.secret))
        }
    }

    // 상황: 본문(값이 아님)에 줄바꿈이 있는 JSON 을 보낸다.
    // 기대: 줄바꿈은 curl 이 푸는 이스케이프(\n)로 들어가 한 줄로 남는다. 본문 줄바꿈을 막으면 여러 줄 본문을 보낼 수 없다.
    func test_본문의_줄바꿈은_이스케이프로_넣는다() throws {
        let request = try APIRequest.build(AuthScheme(baseURL: "https://api.example.com",
                                                      placements: [.init(purpose: .secret, location: .header, name: "X-Key")]),
                                           method: "POST", path: "/items", fields: [field(.secret, fixtureValue(1))])
        let config = try CurlConfig.render(request, body: Data("{\n\"a\": 1\n}".utf8))
        XCTAssertTrue(config.contains(#"data-binary = "{\n\"a\": 1\n}""#), config)
        XCTAssertTrue(config.contains(#"request = "POST""#))
        XCTAssertTrue(config.contains(#"proto = "=http,https""#))
        XCTAssertFalse(config.contains("location"), "리다이렉트를 따라가지 않는다")
        XCTAssertThrowsError(try CurlConfig.render(request, body: Data([0xFF, 0xFE])))
    }

    // MARK: Basic 인증 (#1529)

    private func basicRequest(_ account: String, _ password: String) throws -> BuiltAPIRequest {
        try APIRequest.build(AuthScheme(baseURL: "https://ci.example.com", placements: [.basic(account: .account, password: .secret)]),
                             method: "GET", path: "/job/x/api/json", fields: [field(.account, account), field(.secret, password)])
    }

    // 상황: 계정과 토큰으로 Basic 인증 헤더를 만든다.
    // 기대: RFC 7617 의 예와 같다(§2, §2.1 UTF-8). 다르면 대상이 401 을 준다.
    func test_Basic_헤더는_RFC_7617_의_예와_같다() throws {
        XCTAssertEqual(try basicRequest("Aladdin", "open sesame").headers.map(\.value), ["Basic QWxhZGRpbjpvcGVuIHNlc2FtZQ=="])
        XCTAssertEqual(try basicRequest("test", "123\u{A3}").headers.map(\.value), ["Basic dGVzdDoxMjPCow=="])
        XCTAssertEqual(try basicRequest("a", "b:c").headers.map(\.name), ["Authorization"], "암호의 : 은 쓸 수 있다")
    }

    // 계정에 : 이 있으면 대상이 다른 계정 · 암호로 나눠 읽는다. 줄바꿈 · 제어 문자는 RFC 7617 이 금한다.
    func test_Basic_에_쓸_수_없는_값은_보내지_않는다() {
        for (account, password, purpose) in [("a:b", "x", Purpose.account), ("", "x", .account), ("a\n", "x", .account), ("a\u{07}", "x", .account), ("a", "x\r\ny", .secret), ("a", "x\u{01}", .secret)] {
            XCTAssertThrowsError(try basicRequest(account, password)) { XCTAssertEqual($0 as? AdapterRejection, .unsafeValue(purpose)) }
        }
    }

    // 상황: 대상이 받은 헤더를 응답에 그대로 돌려준다.
    // 기대: 합쳐 인코딩한 값도 가린다. 금고의 값과 바이트가 달라 따로 알려 주지 않으면 에이전트가 그것으로 계정과 토큰을 되살린다.
    func test_합친_값도_출력에서_가린다() throws {
        final class Capture: CommandRunning {
            var launch: CommandLaunch?
            final class Handle: CommandHandle { func terminate() {} }
            func start(_ launch: CommandLaunch, output: @escaping (AgentOutputStream, Data) -> Void,
                       completion: @escaping (Int32) -> Void) throws -> CommandHandle {
                self.launch = launch
                return Handle()
            }
        }
        let runner = Capture()
        let item = VaultItem(environment: "dev", name: "ci", destination: .none, fields: [], inputOrder: [],
                             authScheme: AuthScheme(baseURL: "https://ci.example.com", placements: [.basic(account: .account, password: .secret)]))
        let fields = [field(.account, "Aladdin"), field(.secret, "open sesame")]
        _ = try APIAdapter(runner: runner).deliver(DeliveryRequest(item: item, adapter: .api, action: "GET", arguments: ["/"]),
                                                   context: DeliveryContext(fields: fields), output: { _, _ in }, completion: { _ in })
        let launch = try XCTUnwrap(runner.launch)
        var masker = OutputMasker(secretBytes: launch.secrets)
        let echoed = masker.feed(Data("{\"Authorization\": \"Basic QWxhZGRpbjpvcGVuIHNlc2FtZQ==\"} open sesame".utf8)) + masker.finish()
        XCTAssertEqual(String(decoding: echoed, as: UTF8.self), "{\"Authorization\": \"Basic ***\"} ***")
        XCTAssertFalse(launch.arguments.joined().contains("QWxhZGRpbj"), "명령 인자에는 값이 없다")
        XCTAssertTrue(String(decoding: try XCTUnwrap(launch.standardInput), as: UTF8.self).contains("header = \"Authorization: Basic QWxh"))
        XCTAssertFalse("\(try basicRequest("Aladdin", "open sesame"))".contains("QWxh"), "문자열 출력에도 없다")
    }

    // MARK: 요청 주소

    // 상황: 인증 방식이 경로 자리 · 질의 · 헤더에 값을 넣는다.
    // 기대: 경로 자리 표시는 퍼센트 인코딩한 값으로 바뀌고, 질의는 붙고, 헤더는 값 그대로다. 인코딩하지 않으면 값의 / ? & 가 주소 구조를 바꾼다.
    func test_인증_방식대로_경로_질의_헤더에_값을_넣는다() throws {
        let scheme = AuthScheme(baseURL: "https://api.example.com:8443/base/",
                                placements: [.init(purpose: .account, location: .path, name: "tenant"),
                                             .init(purpose: .secret, location: .query, name: "sig"),
                                             .init(purpose: .appKey, location: .header, name: "X-App-Key")])
        let built = try APIRequest.build(scheme, method: "GET", path: "/t/{tenant}/items?x=1",
                                         fields: [field(.account, "a/b?c"), field(.secret, "s&t=u"), field(.appKey, "k")])
        XCTAssertEqual(built.url, "https://api.example.com:8443/base/t/a%2Fb%3Fc/items?x=1&sig=s%26t%3Du")
        XCTAssertEqual(built.headers.map(\.name), ["X-App-Key"])
        XCTAssertEqual(built.headers.map(\.value), ["k"])
        XCTAssertNil(built.connectTo)
    }

    // 상황: 인증 방식이 헤더에 「Bearer 」 접두를 둔다.
    // 기대: 헤더 값은 접두 + 값이다. 접두가 없으면 Authorization: Bearer 형식의 API 를 부를 수 없다. 접두는 헤더에만 두고 줄바꿈은 거부한다.
    func test_헤더_접두는_값_앞에_붙고_헤더에만_둔다() throws {
        let scheme = AuthScheme(baseURL: "https://api.example.com",
                                placements: [.init(purpose: .secret, location: .header, name: "Authorization", prefix: "Bearer ")])
        let built = try APIRequest.build(scheme, method: "GET", path: "/", fields: [field(.secret, "tok")])
        XCTAssertEqual(built.headers.map(\.value), ["Bearer tok"])
        let onQuery = AuthScheme(baseURL: "https://api.example.com",
                                 placements: [.init(purpose: .secret, location: .query, name: "k", prefix: "Bearer ")])
        XCTAssertThrowsError(try onQuery.validate(purposes: [.secret])) { XCTAssertEqual($0 as? AuthScheme.Rejection, .invalidPrefix) }
        let newline = AuthScheme(baseURL: "https://api.example.com",
                                 placements: [.init(purpose: .secret, location: .header, name: "Authorization", prefix: "Bearer\r\nX: 1 ")])
        XCTAssertThrowsError(try newline.validate(purposes: [.secret])) { XCTAssertEqual($0 as? AuthScheme.Rejection, .invalidPrefix) }
    }

    // 상황: 경로 인자에 사용자 정보 · 다른 호스트를 끼워 넣는다.
    // 기대: 기본 주소의 scheme · host · port 밖이면 거부한다.
    func test_조립한_주소가_기본_주소_밖이면_거부한다() {
        let scheme = AuthScheme(baseURL: "https://api.example.com", placements: [.init(purpose: .secret, location: .query, name: "k")])
        for path in ["//evil.example/x", "https://evil.example/x", "@evil.example/x", "/a b", "/a\\b", "/a#b"] {
            XCTAssertThrowsError(try APIRequest.path([path]), path)
        }
        XCTAssertEqual(try APIRequest.build(scheme, method: "GET", path: "/@evil.example/x", fields: [field(.secret, "v")]).url,
                       "https://api.example.com/@evil.example/x?k=v")
    }

    // 상황: 터널이 열려 있다.
    // 기대: 주소는 기본 주소 그대로이고 그 host:port 로의 연결만 터널 포트로 돌린다(기본 포트 포함). TLS 호스트 확인이 그대로다.
    func test_터널이_있으면_연결만_터널_포트로_돌린다() throws {
        let scheme = AuthScheme(baseURL: "http://api.internal", placements: [.init(purpose: .secret, location: .header, name: "X-Key")])
        let built = try APIRequest.build(scheme, method: "HEAD", path: "/health", fields: [field(.secret, "v")], tunnelPort: 40002)
        XCTAssertEqual(built.url, "http://api.internal/health")
        XCTAssertEqual(built.connectTo, "api.internal:80:127.0.0.1:40002")
        XCTAssertTrue(try CurlConfig.render(built, body: nil).contains("\nhead\n"))
    }

    // MARK: ssh 설정

    // 상황: SSH 항목의 주소가 호스트:포트이고 계정이 있다. 주소에 공백 · 줄바꿈을 넣은 항목도 있다.
    // 기대: 설정은 HostName · Port · User 로 표준 입력에 간다. 설정 문법을 바꿀 수 있는 값은 거부한다.
    func test_ssh_설정은_주소와_계정을_담고_문법을_바꾸는_값은_거부한다() throws {
        let config = try SSHAdapter.config([field(.address, "bastion.example.com:2222"), field(.account, "deploy")])
        XCTAssertTrue(config.contains("HostName bastion.example.com\n  Port 2222\n  User deploy\n"), config)
        XCTAssertTrue(config.contains("BatchMode yes"))
        for bad in ["host name", "host\nProxyCommand x", "host:99999", "\"host\""] {
            XCTAssertThrowsError(try SSHAdapter.config([field(.address, bad)]), bad)
        }
        XCTAssertThrowsError(try SSHAdapter.config([field(.account, "deploy")])) {
            XCTAssertEqual($0 as? AdapterRejection, .missingField(.address))
        }
    }

    // MARK: 타이핑

    // 상황: 단축키 입력이 포트로 타이핑 어댑터를 부른다.
    // 기대: 입력 순서대로 필드 · Tab · Enter 를 치고, 필드 하나만 칠 수도 있으며, 파일 키는 치지 않는다(지금 동작과 같다).
    func test_타이핑_어댑터는_입력_순서대로_치고_파일_키는_치지_않는다() throws {
        var draft = try webItem()
        draft.addFile("PEM", contents: dummyKeyFile(), fileName: "k.pem")
        let contents = try vaultContents(draft)
        let item = contents.sortedItems[0]
        let typer = RecordingTyper()
        let port = AdapterPort(adapters: [TypingAdapter(typer: typer)], verifier: FakeVerifier())
        let fields = try contents.resolvedFields(of: item)
        for (action, arguments) in [("type", [String]()), ("type-field", ["암호"]), ("type-field", ["PEM"])] {
            let plan = try port.plan(DeliveryRequest(item: item, adapter: .typing, action: action, arguments: arguments),
                                     registry: contents.adapterRegistry)
            XCTAssertEqual(plan.access, .write)
            port.deliver(plan, context: DeliveryContext(fields: fields), tunnel: nil, output: { _, _ in }) { _ in }
        }
        XCTAssertEqual(typer.typed, [[.text("dummy-user"), .tab, .text(fixtureValue(1))], [.text(fixtureValue(1))]])
        XCTAssertEqual(try contents.typingSteps(for: item), typer.typed[0])
    }

    // 상황: 웹 로그인 화면이 앞에 있을 때 로그인 항목을 입력한다. 필드 하나만 입력하는 요청도 온다.
    // 기대: 로그인 항목은 아이디와 암호를 한 번에 넘기고 치지 않는다. 둘 다 하면 값이 두 번 들어간다. 필드 하나는 커서 자리에 친다.
    func test_웹_로그인_화면이면_한_번에_넣고_치지_않는다() throws {
        var draft = try webItem()
        draft.item.inputOrder.append(.enter)
        let contents = try vaultContents(draft)
        let typer = RecordingTyper()
        typer.fillResult = 0
        try deliver(contents, "type", [], to: typer)
        XCTAssertEqual(typer.filled, [LoginCredentials(account: "dummy-user", password: fixtureValue(1), submits: true)])
        XCTAssertEqual(typer.typed, [])
        try deliver(try vaultContents(try webItem()), "type", [], to: typer)
        XCTAssertEqual(typer.filled.last?.submits, false, "입력 순서에 Enter 가 없는데 누르면 사람이 확인하기 전에 로그인된다")
        try deliver(contents, "type-field", ["암호"], to: typer)
        XCTAssertEqual(typer.filled.count, 2)
        XCTAssertEqual(typer.typed, [[.text(fixtureValue(1))]])
    }

    // 상황: 아이디와 암호 말고 다른 값도 입력하거나, 중간에 Enter 로 화면을 넘기거나, 아이디 필드의 용도가 일반인 항목이다.
    // 기대: 한 번에 넣지 않고 사람이 정한 순서대로 친다. 한 번에 넣으면 나머지 값이 빠진다.
    func test_입력_순서를_따로_정한_항목은_순서대로_친다() throws {
        var extra = try webItem()
        extra.addField("조직", purpose: .general, value: .text("dummy-org", isSecret: false))
        extra.item.inputOrder = [.field(name: "아이디"), .tab, .field(name: "암호"), .tab, .field(name: "조직")]
        var twoSteps = try webItem()
        twoSteps.item.inputOrder = [.field(name: "아이디"), .enter, .field(name: "암호")]
        var general = try webItem()
        general.item.fields[0].purpose = .general
        for draft in [extra, twoSteps, general] {
            let contents = try vaultContents(draft)
            XCTAssertFalse(LoginFill.applies(to: contents.sortedItems[0]))
            let typer = RecordingTyper()
            typer.fillResult = 0
            try deliver(contents, "type", [], to: typer)
            XCTAssertEqual(typer.filled, [])
            XCTAssertEqual(typer.typed, [try contents.typingSteps(for: contents.sortedItems[0])])
        }
    }

    private func deliver(_ contents: VaultContents, _ action: String, _ arguments: [String], to typer: RecordingTyper) throws {
        let item = contents.sortedItems[0]
        let port = AdapterPort(adapters: [TypingAdapter(typer: typer)], verifier: FakeVerifier())
        let plan = try port.plan(DeliveryRequest(item: item, adapter: .typing, action: action, arguments: arguments),
                                 registry: contents.adapterRegistry)
        port.deliver(plan, context: DeliveryContext(fields: try contents.resolvedFields(of: item)), tunnel: nil, output: { _, _ in }) { _ in }
    }

    // MARK: 금고 호환 · 응답

    // 상황: #1485 의 터널 · 어댑터 · 등록표 키가 없는 이전 금고 본문을 연다.
    // 기대: 터널 · 어댑터는 없음, 등록한 프로그램은 없음으로 읽고 등록표에는 앱에 든 셋이 있다. 읽지 못하면 이전 금고의 항목을 잃는다.
    func test_이전_금고는_터널과_등록한_프로그램이_없는_것으로_읽는다() throws {
        let contents = try vaultContents(try webItem())
        var object = try olderBody(contents, version: 2)
        object.removeValue(forKey: "registeredPrograms")
        var items = object["items"] as! [[String: Any]]
        items[0].removeValue(forKey: "tunnel")
        items[0].removeValue(forKey: "adapter")
        object["items"] = items
        let decoded = try JSONDecoder().decode(VaultContents.self, from: try JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(decoded.sortedItems[0].tunnel)
        XCTAssertNil(decoded.sortedItems[0].adapter)
        XCTAssertEqual(decoded.registeredPrograms, [])
        XCTAssertEqual(decoded.adapterRegistry.map(\.id), [.typing, .ssh, .api])
    }

    // 상황: 사람이 프로그램을 등록하다 Touch ID 를 거절하거나, 앱에 든 어댑터 식별자 · 상대 경로로 등록한다.
    // 기대: 등록하지 않는다. 확인 없이 등록되면 아무 프로그램이 값을 받는다.
    func test_프로그램_등록은_지문_확인과_절대_경로가_있어야_한다() throws {
        var contents = VaultContents()
        let verifier = FakeVerifier()
        verifier.digests["/opt/p"] = "aa"
        XCTAssertThrowsError(try contents.registerProgram(kind: AdapterKind(rawValue: "p"), displayName: "p", path: "/opt/p", actions: [],
                                                          verifier: verifier, approve: { _ in false }))
        XCTAssertThrowsError(try contents.registerProgram(kind: .ssh, displayName: "p", path: "/opt/p", actions: [],
                                                          verifier: verifier, approve: { _ in true }))
        XCTAssertThrowsError(try contents.registerProgram(kind: AdapterKind(rawValue: "p"), displayName: "p", path: "p", actions: [],
                                                          verifier: verifier, approve: { _ in true }))
        XCTAssertEqual(contents.registeredPrograms, [])
        var reasons: [String] = []
        try contents.registerProgram(kind: AdapterKind(rawValue: "p"), displayName: "도구", path: "/opt/p", actions: [],
                                     verifier: verifier, approve: { reasons.append($0); return true })
        XCTAssertEqual(contents.registeredPrograms.map(\.pin), [.sha256(path: "/opt/p", digest: "aa")])
        XCTAssertEqual(reasons, ["어댑터 등록: 도구 · /opt/p"])
    }

    // 상황: 에이전트가 nook secrets show 로 API 항목을 본다.
    // 기대: 출력에 필드 이름 · 용도 · 위임 · 인증 방식 유무 · 터널만 있고 값은 없다.
    func test_항목_보기_출력에_값이_없다() throws {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "api", destination: .none, fields: [], inputOrder: []))
        draft.addText("앱키", fixtureValue(31), purpose: .appKey)
        let contents = try vaultContents(draft)
        let text = AgentShowing.render(AgentShownItem(contents.sortedItems[0], reference: contents.sortedItems[0].reference, tunnelVia: nil, now: Date()))
        XCTAssertTrue(text.contains("앱키\tappKey(앱키)"), text)
        XCTAssertTrue(text.contains("위임 api: 읽기 켬 · 쓰기 끔"), text)
        XCTAssertTrue(text.contains("인증 방식: 없음"), text)
        XCTAssertFalse(text.contains(fixtureValue(31)))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(AgentShownItem(contents.sortedItems[0], reference: contents.sortedItems[0].reference, tunnelVia: nil, now: Date())),
                              as: UTF8.self).contains(fixtureValue(31)))
    }
}

/// 친 단계를 모으는 키 입력기.
final class RecordingTyper: KeyTyping {
    private(set) var typed: [[TypingStep]] = []
    private(set) var filled: [LoginCredentials] = []
    /// 웹 로그인 화면에 넣은 결과. nil 이면 넣을 자리를 정하지 못한 화면이다.
    var fillResult: Int32?

    func fill(_ login: LoginCredentials) -> Int32? {
        guard let fillResult else { return nil }
        filled.append(login)
        return fillResult
    }

    func type(_ steps: [TypingStep]) -> Int32 {
        typed.append(steps)
        return 0
    }
}
