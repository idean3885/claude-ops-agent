import XCTest
@testable import NookCore

/// 자격 증명 전달 포트 · 어댑터 (ADR-0053 「도메인」 · 「컴포넌트 다이어그램」 · docs/design/secrets.md 「흐름」 에이전트 요청 · 어댑터 등록, #1485).
/// 실제 진입점(AgentService.connect → AdapterPort → 어댑터)을 가짜 실행기로 돌린다. 네트워크 · ssh 접속은 하지 않는다.
final class CredentialDeliveryTests: XCTestCase {
    private let clock = TestClock()
    private var directory: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nook-delivery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = URL(fileURLWithPath: realPath(base.path))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: 준비

    private let appKey = fixtureValue(21)
    private let secret = fixtureValue(22)
    private let scheme = AuthScheme(baseURL: "https://api.example.com/v1",
                                    placements: [.init(purpose: .appKey, location: .header, name: "X-App-Key"),
                                                 .init(purpose: .secret, location: .query, name: "sig")])

    private func apiItem(delegation: Delegation? = nil, authScheme: AuthScheme?? = nil, tunnel: VaultItem.Tunnel? = nil) -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "api", destination: .none, fields: [], inputOrder: [],
                                              delegations: delegation.map { [.api: $0] } ?? [:],
                                              authScheme: authScheme ?? scheme, tunnel: tunnel))
        draft.addText("앱키", appKey, purpose: .appKey)
        draft.addText("시크릿", secret, purpose: .secret)
        return draft
    }

    private func sshItem(delegation: Delegation? = nil) -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "prod", name: "bastion", destination: .none, fields: [], inputOrder: [],
                                              delegations: delegation.map { [.ssh: $0] } ?? [:]))
        draft.addFile("PEM", contents: dummyKeyFile(), fileName: "bastion.pem")
        draft.addText("주소", "bastion.example.com", isSecret: false, purpose: .address)
        draft.addText("계정", "deploy", isSecret: false, purpose: .account)
        return draft
    }

    private struct Fixture {
        let vault: FakeAgentVault
        let runner: ScriptedRunner
        let events: RecordedEvents
        let verifier: FakeVerifier
        let service: AgentService
    }

    private func makeService(_ drafts: [ItemDraft], extra: [CredentialAdapter] = [],
                             programs: (inout VaultContents, FakeVerifier) throws -> Void = { _, _ in }) throws -> Fixture {
        var contents = VaultContents()
        for draft in drafts { try contents.save(draft) }
        let verifier = FakeVerifier()
        try programs(&contents, verifier)
        let vault = FakeAgentVault(contents: contents, isOpen: true)
        let runner = ScriptedRunner()
        let events = RecordedEvents()
        let port = AdapterPort(adapters: [SSHAdapter(runner: runner, keyFiles: RunKeyFiles(root: directory.appendingPathComponent("run")),
                                                     freePort: { 40001 }, isListening: { _ in true }),
                                          APIAdapter(runner: runner)] + extra,
                               programAdapter: { ProgramAdapter(registration: $0, runner: runner) },
                               verifier: verifier, schedule: { $0() })
        let service = AgentService(vault: vault, port: port,
                                   events: events, originals: RemainingOriginals(url: directory.appendingPathComponent("remaining.json")),
                                   now: { [clock] in clock.now })
        return Fixture(vault: vault, runner: runner, events: events, verifier: verifier, service: service)
    }

    private final class Collected {
        var data: [AgentOutputStream: Data] = [:]
        func text(_ stream: AgentOutputStream) -> String { String(decoding: data[stream] ?? Data(), as: UTF8.self) }
    }

    @discardableResult
    private func connect(_ fixture: Fixture, _ item: String, _ action: String, _ arguments: [String],
                         proposal: AuthScheme? = nil, output: Collected = Collected()) -> Result<Int32, AgentService.Denial>? {
        var result: Result<Int32, AgentService.Denial>?
        fixture.service.connect(AgentConnectRequest(item: item, action: action, arguments: arguments, authScheme: proposal,
                                                    workingDirectory: directory.path),
                                callerPID: 42, output: { output.data[$0, default: Data()] += $1 }, completion: { result = $0 })
        return result
    }

    private func denialCode(_ result: Result<Int32, AgentService.Denial>?) -> AgentService.Denial.Code? {
        if case .failure(let denial)? = result { return denial.code }
        return nil
    }

    private func standardInput(_ launch: CommandLaunch) -> String {
        String(decoding: launch.standardInput ?? Data(), as: UTF8.self)
    }

    // MARK: 위임

    // 상황: 사람이 API 항목의 읽기만 맡겼고(기본), 에이전트가 같은 토큰으로 조회와 생성을 부른다.
    // 기대: GET 은 실행하고 POST 는 사람에게 묻기 전에 거부한다. POST 가 통과하면 읽기만 맡긴 토큰으로 대상이 바뀐다.
    func test_API_읽기_위임에서_GET_은_통과하고_POST_는_거부한다() throws {
        let fixture = try makeService([apiItem()])
        XCTAssertEqual(denialCode(connect(fixture, "dev/api", "POST", ["/items"])), .writeNotDelegated)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
        XCTAssertEqual(fixture.vault.confirmReasons, [])
        guard case .success(0)? = connect(fixture, "dev/api", "GET", ["/items"]) else { return XCTFail() }
        XCTAssertEqual(fixture.runner.launches.map(\.executable), [APIAdapter.defaultExecutable])
        XCTAssertEqual(fixture.vault.confirmReasons, [])
    }

    // 상황: 두 API 항목이 같은 시크릿 값을 참조한다. 한 항목은 읽기를 맡겼고 다른 항목은 읽기를 껐다(#1485).
    // 기대: 위임은 값이 아니라 요청한 항목에서 본다. 맡긴 항목은 실행하고 끈 항목은 거부한다. 값에 위임을 두면 한 항목의 위임이 같은 값을 쓰는 다른 항목으로 새어 나간다.
    func test_위임은_값이_아니라_가리키는_항목에서_판정한다() throws {
        let shared = apiItem()
        let secretID = try XCTUnwrap(shared.item.fields.first { $0.purpose == .secret }).valueID
        var other = ItemDraft(item: VaultItem(environment: "dev", name: "api2", destination: .none, fields: [], inputOrder: [],
                                              delegations: [.api: Delegation(read: false)], authScheme: scheme))
        other.addText("앱키", appKey, purpose: .appKey)
        other.addReference("시크릿", purpose: .secret, valueID: secretID)
        let fixture = try makeService([shared, other])
        XCTAssertEqual(denialCode(connect(fixture, "dev/api2", "GET", ["/items"])), .readNotDelegated)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
        guard case .success(0)? = connect(fixture, "dev/api", "GET", ["/items"]) else { return XCTFail() }
        XCTAssertEqual(fixture.runner.launches.count, 1)
    }

    // 상황: 사람이 긴급 조치로 쓰기를 켰다(30분). 30분 안의 쓰기와 지난 뒤의 쓰기.
    // 기대: 안에서는 실행마다 지문을 받고 실행하고, 지난 뒤에는 거부한다. 지나도 통과하면 사람이 맡긴 시간 밖에서 대상이 바뀐다.
    func test_쓰기_위임은_켜진_30분_동안만_실행마다_지문을_받는다() throws {
        var delegation = Delegation.default
        delegation.grantWrite(at: clock.now)
        let fixture = try makeService([apiItem(delegation: delegation)])
        clock.advance(29 * 60)
        guard case .success(0)? = connect(fixture, "dev/api", "POST", ["/items"]) else { return XCTFail() }
        guard case .success(0)? = connect(fixture, "dev/api", "DELETE", ["/items/1"]) else { return XCTFail() }
        XCTAssertEqual(fixture.vault.confirmReasons.count, 2)
        clock.advance(2 * 60)
        XCTAssertEqual(denialCode(connect(fixture, "dev/api", "POST", ["/items"])), .writeNotDelegated)
        XCTAssertEqual(fixture.runner.launches.count, 2)
        XCTAssertEqual(fixture.vault.confirmReasons.count, 2)
    }

    // 상황: 쓰기가 켜져 있지만 사람이 그 실행의 Touch ID 를 거절한다.
    // 기대: 실행하지 않는다. 켜져 있다는 것만으로 실행하면 사람이 모르는 쓰기가 생긴다.
    func test_쓰기가_켜져_있어도_지문을_거절하면_실행하지_않는다() throws {
        var delegation = Delegation.default
        delegation.grantWrite(at: clock.now)
        let fixture = try makeService([apiItem(delegation: delegation)])
        fixture.vault.confirmFailure = EnclaveFailure.cancelled
        XCTAssertEqual(denialCode(connect(fixture, "dev/api", "PUT", ["/items/1"])), .approvalFailed)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // 상황: SSH 항목의 읽기 위임을 사람이 껐다.
    // 기대: 조회(exec)도 거부한다. 원격 명령 내용으로 읽기를 가리지 않으므로 exec-write 는 쓰기 위임을 본다.
    func test_SSH_는_동작_이름으로_읽기_쓰기를_정한다() throws {
        let off = try makeService([sshItem(delegation: Delegation(read: false))])
        XCTAssertEqual(denialCode(connect(off, "prod/bastion", "exec", ["--", "uptime"])), .readNotDelegated)
        let on = try makeService([sshItem()])
        XCTAssertEqual(denialCode(connect(on, "prod/bastion", "exec-write", ["--", "uptime"])), .writeNotDelegated)
        guard case .success(0)? = connect(on, "prod/bastion", "exec", ["--", "uptime"]) else { return XCTFail() }
        XCTAssertEqual(on.runner.launches.count, 1)
    }

    // MARK: 대상 밖

    // 상황: 에이전트가 경로 자리에 다른 호스트의 절대 주소 · `//` 주소를 넣는다.
    // 기대: 실행하지 않는다. 통과하면 항목의 앱키가 다른 호스트로 간다.
    func test_기본_주소_밖_절대_URL_은_거부한다() throws {
        let fixture = try makeService([apiItem()])
        for path in ["https://evil.example/x", "//evil.example/x", "evil.example/x"] {
            XCTAssertEqual(denialCode(connect(fixture, "dev/api", "GET", [path])), .outsideTarget, path)
        }
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // 상황: API 항목이 SSH 항목을 거치는 터널 너머에 있다.
    // 기대: 터널을 먼저 열고(SSH 항목의 읽기 위임), curl 은 기본 주소의 host:port 로의 연결만 터널 포트로 돌리며, 끝나면 터널을 닫는다.
    //       터널이 연 주소 밖(절대 주소)으로 보내는 요청은 터널을 열기 전에 거부한다.
    func test_터널_너머_API_는_터널이_연_주소로만_보낸다() throws {
        let bastion = sshItem()
        let api = apiItem(tunnel: VaultItem.Tunnel(viaItemID: bastion.item.id, remoteHost: "api.internal", remotePort: 8443))
        let fixture = try makeService([bastion, api])
        XCTAssertEqual(denialCode(connect(fixture, "dev/api", "GET", ["http://127.0.0.2:9000/x"])), .outsideTarget)
        XCTAssertTrue(fixture.runner.launches.isEmpty)

        guard case .success(0)? = connect(fixture, "dev/api", "GET", ["/items"]) else { return XCTFail() }
        XCTAssertEqual(fixture.runner.launches.map(\.executable), [SSHAdapter.defaultExecutable, APIAdapter.defaultExecutable])
        let tunnel = fixture.runner.launches[0]
        XCTAssertTrue(tunnel.arguments.contains("127.0.0.1:40001:api.internal:8443"), "\(tunnel.arguments)")
        XCTAssertTrue(tunnel.arguments.contains("-N"))
        let config = standardInput(fixture.runner.launches[1])
        XCTAssertTrue(config.contains("url = \"https://api.example.com/v1/items?sig="), config)
        XCTAssertTrue(config.contains("connect-to = \"api.example.com:443:127.0.0.1:40001\""), config)
        XCTAssertEqual(fixture.runner.terminated, [0])
    }

    // 상황: 터널 항목의 읽기 위임을 사람이 껐다.
    // 기대: 터널을 열지 않고 거부한다. 터널은 SSH 항목으로 원격에 닿는 일이라 그 항목의 위임을 따른다.
    func test_터널_항목의_읽기_위임이_꺼져_있으면_열지_않는다() throws {
        let bastion = sshItem(delegation: Delegation(read: false))
        let api = apiItem(tunnel: VaultItem.Tunnel(viaItemID: bastion.item.id, remoteHost: "api.internal", remotePort: 8443))
        let fixture = try makeService([bastion, api])
        XCTAssertEqual(denialCode(connect(fixture, "dev/api", "GET", ["/items"])), .readNotDelegated)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // MARK: 실행 파일 고정

    private let programPath = "/opt/tools/deploy-helper"

    private func registerProgram(_ contents: inout VaultContents, _ verifier: FakeVerifier) throws {
        verifier.digests[programPath] = "aaaa"
        try contents.registerProgram(kind: AdapterKind(rawValue: "deploy"), displayName: "배포 도우미", path: programPath,
                                     actions: [RegisteredAction(name: "status", access: .read),
                                               RegisteredAction(name: "rollout", access: nil)],
                                     verifier: verifier, approve: { _ in true })
    }

    private func programItem() -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: "prod", name: "deploy", destination: .none, fields: [], inputOrder: [],
                                              adapter: AdapterKind(rawValue: "deploy")))
        draft.addText("토큰", appKey, purpose: .secret)
        return draft
    }

    // 상황: 사람이 등록한 프로그램 파일이 등록 뒤 바뀌었다(바꿔치기 · 업데이트).
    // 기대: 실행하지 않고 「다시 확인 필요」로 거부한다. 사람이 Touch ID 로 다시 확인해야 새 해시로 실행한다.
    //       바뀐 파일을 실행하면 바꿔치기한 프로그램이 값을 받는다.
    func test_고정한_실행_파일이_바뀐_등록_프로그램은_다시_확인하기_전까지_실행하지_않는다() throws {
        let fixture = try makeService([programItem()], programs: registerProgram)
        fixture.verifier.digests[programPath] = "bbbb"
        guard case .failure(let denial)? = connect(fixture, "prod/deploy", "status", []) else { return XCTFail() }
        XCTAssertEqual(denial.code, .needsReconfirmation)
        XCTAssertTrue(denial.message.contains("다시 확인 필요"), denial.message)
        XCTAssertTrue(fixture.runner.launches.isEmpty)

        XCTAssertThrowsError(try fixture.vault.contents.reconfirmProgram(AdapterKind(rawValue: "deploy"), verifier: fixture.verifier,
                                                                         approve: { _ in false }))
        XCTAssertEqual(denialCode(connect(fixture, "prod/deploy", "status", [])), .needsReconfirmation)
        try fixture.vault.contents.reconfirmProgram(AdapterKind(rawValue: "deploy"), verifier: fixture.verifier, approve: { _ in true })
        guard case .success(0)? = connect(fixture, "prod/deploy", "status", []) else { return XCTFail() }
        XCTAssertEqual(fixture.runner.launches.map(\.executable), [programPath])
    }

    // 상황: 앱에 든 SSH · API 통신이 부르는 시스템 실행 파일이 Apple 서명이 아니다(바꿔치기).
    // 기대: 실행하지 않는다. 해시가 아니라 서명 요건으로 보므로 OS 업데이트로 해시가 바뀌어도 막히지 않는다(FakeVerifier 는 해시를 보지 않는다).
    func test_앱에_든_어댑터의_시스템_실행_파일이_Apple_서명이_아니면_실행하지_않는다() throws {
        let fixture = try makeService([apiItem()])
        fixture.verifier.appleSigned = []
        XCTAssertEqual(denialCode(connect(fixture, "dev/api", "GET", ["/items"])), .needsReconfirmation)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // 상황: 등록한 프로그램의 동작 표시: status 는 읽기, rollout 은 표시 없음, 목록 밖 동작.
    // 기대: 표시 없는 동작 · 목록 밖 동작은 쓰기로 보고 쓰기 위임을 요구한다. 읽기로 보면 사람이 표시하지 않은 동작이 맡겨진다.
    func test_등록한_프로그램의_표시_없는_동작은_쓰기로_본다() throws {
        let fixture = try makeService([programItem()], programs: registerProgram)
        XCTAssertEqual(denialCode(connect(fixture, "prod/deploy", "rollout", [])), .writeNotDelegated)
        XCTAssertEqual(denialCode(connect(fixture, "prod/deploy", "unlisted", [])), .writeNotDelegated)
        guard case .success(0)? = connect(fixture, "prod/deploy", "status", ["--all"]) else { return XCTFail() }
    }

    // MARK: 값 전달

    // 상황: API 통신 · SSH · 등록한 프로그램으로 값을 건넨다.
    // 기대: 값은 자식의 명령 인자 · 환경 변수에 없고 표준 입력에만 있다. 인자 · 환경은 같은 사용자의 다른 프로세스에 보인다(ps, 상속).
    func test_값은_명령_인자와_환경_변수에_없고_표준_입력에만_있다() throws {
        let fixture = try makeService([apiItem(), sshItem(), programItem()], programs: registerProgram)
        _ = connect(fixture, "dev/api", "GET", ["/items"])
        _ = connect(fixture, "prod/bastion", "exec", ["--", "uptime"])
        _ = connect(fixture, "prod/deploy", "status", [])
        XCTAssertEqual(fixture.runner.launches.count, 3)
        let values = [appKey, secret, "bastion.example.com", "deploy", fixtureValue(11)]
        for launch in fixture.runner.launches {
            let exposed = launch.arguments + launch.environment.keys + launch.environment.values
            for value in values {
                XCTAssertFalse(exposed.contains { $0.contains(value) }, "\(launch.executable)")
            }
        }
        let curl = fixture.runner.launches[0]
        XCTAssertEqual(curl.arguments, ["-q", "-K", "-"])
        XCTAssertTrue(standardInput(curl).contains("header = \"X-App-Key: \(appKey)\""))
        XCTAssertTrue(standardInput(curl).contains("sig=\(secret)"))
        let ssh = fixture.runner.launches[1]
        XCTAssertEqual(Array(ssh.arguments.prefix(4)), ["-T", "-F", "/dev/stdin", "-i"], "표준 입력이 설정이라 가상 터미널을 쓰지 않는다(경고 줄이 출력에 섞이지 않게)")
        XCTAssertEqual(Array(ssh.arguments.suffix(3)), [SSHAdapter.hostAlias, "--", "uptime"])
        XCTAssertTrue(standardInput(ssh).contains("HostName bastion.example.com"))
        XCTAssertTrue(standardInput(ssh).contains("User deploy"))
        let program = try JSONSerialization.jsonObject(with: fixture.runner.launches[2].standardInput ?? Data()) as? [String: Any]
        XCTAssertEqual(program?["values"] as? [String: String], ["secret": appKey])
        XCTAssertEqual(program?["action"] as? String, "status")
    }

    // 상황: SSH 실행이 끝났다(성공 · 실패).
    // 기대: 파일 키 임시 파일은 실행 동안만 있고 끝나면 지운다. 남으면 평문 키가 디스크에 상주한다.
    func test_SSH_파일_키는_실행_동안만_있다() throws {
        let fixture = try makeService([sshItem()])
        var pathDuringRun: String?
        fixture.runner.onLaunch = { launch in
            if let index = launch.arguments.firstIndex(of: "-i") {
                pathDuringRun = launch.arguments[index + 1]
                XCTAssertEqual(try? Data(contentsOf: URL(fileURLWithPath: pathDuringRun!)), dummyKeyFile())
            }
        }
        fixture.runner.exitCode = 255
        _ = connect(fixture, "prod/bastion", "exec", ["--", "uptime"])
        XCTAssertNotNil(pathDuringRun)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pathDuringRun ?? "/"))
    }

    // MARK: 인증 방식 첫 요청

    // 상황: 인증 방식이 없는 API 항목. 에이전트가 제안 없이 부르고, 제안과 함께 부른다(대상이 200 · 401 로 답함), 사람이 저장을 거절한다.
    // 기대: 제안이 없으면 형식 안내와 함께 거부한다. 2xx 이고 사람이 Touch ID 로 확인할 때만 저장한다.
    //       실패한 제안 · 확인받지 않은 제안을 저장하면 값이 엉뚱한 자리로 계속 간다.
    func test_인증_방식_제안은_2xx_뒤_사람이_확인할_때만_저장한다() throws {
        let fixture = try makeService([apiItem(authScheme: .some(nil))])
        guard case .failure(let missing)? = connect(fixture, "dev/api", "GET", ["/items"]) else { return XCTFail() }
        XCTAssertEqual(missing.code, .missingAuthScheme)
        XCTAssertTrue(missing.message.contains("--auth-scheme"), missing.message)

        fixture.runner.httpStatus = 401
        _ = connect(fixture, "dev/api", "GET", ["/items"], proposal: scheme)
        XCTAssertNil(fixture.vault.contents.visibleItems[0].authScheme)
        XCTAssertEqual(fixture.vault.confirmReasons, [])

        fixture.runner.httpStatus = 200
        fixture.vault.confirmFailure = EnclaveFailure.cancelled
        let refused = Collected()
        guard case .success(0)? = connect(fixture, "dev/api", "GET", ["/items"], proposal: scheme, output: refused) else { return XCTFail() }
        XCTAssertNil(fixture.vault.contents.visibleItems[0].authScheme)
        XCTAssertTrue(refused.text(.standardError).contains("저장하지 않았다"))

        fixture.vault.confirmFailure = nil
        guard case .success(0)? = connect(fixture, "dev/api", "GET", ["/items"], proposal: scheme) else { return XCTFail() }
        XCTAssertEqual(fixture.vault.contents.visibleItems[0].authScheme, scheme)
        XCTAssertEqual(fixture.vault.confirmReasons.count, 2)
        XCTAssertTrue(fixture.vault.confirmReasons[1].hasPrefix("이 인증 방식을 저장할까요: dev/api"), fixture.vault.confirmReasons[1])
    }

    // 상황: 인증 방식이 이미 있는 항목에 에이전트가 다른 제안을 함께 넘긴다.
    // 기대: 거부한다. 저장된 것과 다른 자리로 값을 보내면 사람이 확인한 인증 방식이 우회된다.
    func test_인증_방식이_있는_항목에는_제안을_받지_않는다() throws {
        let fixture = try makeService([apiItem()])
        let other = AuthScheme(baseURL: "https://api.example.com", placements: [.init(purpose: .appKey, location: .query, name: "k")])
        XCTAssertEqual(denialCode(connect(fixture, "dev/api", "GET", ["/items"], proposal: other)), .badRequest)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // MARK: 사전 조건 · 삭제 예정

    // 상황: 등록한 프로그램이 사람만 할 수 있는 사전 조건(네트워크 연결 등)이 안 돼 종료 코드 75 로 끝난다.
    // 기대: 앱은 첫 줄을 사유로 알리고 멈춘다(종료 코드는 그대로). 알리지 않으면 에이전트가 같은 실패를 되풀이한다.
    func test_종료_코드_75_는_사전_조건_실패로_알리고_멈춘다() throws {
        let fixture = try makeService([programItem()], programs: registerProgram)
        fixture.runner.exitCode = 75
        fixture.runner.standardError = Data("VPN 에 연결해 주세요\n자세한 내용\n".utf8)
        guard case .success(75)? = connect(fixture, "prod/deploy", "status", []) else { return XCTFail() }
        XCTAssertEqual(fixture.events.preconditions.map(\.reason), ["VPN 에 연결해 주세요"])
        XCTAssertEqual(fixture.events.preconditions.map(\.entry.item), ["prod/deploy"])
    }

    // 상황: 사람이 항목을 지워 삭제 예정(10분)이 된 사이 에이전트가 connect · show 를 부른다.
    // 기대: 없는 항목으로 거부한다. 쓰이면 사람이 지운 자격 증명이 10분 동안 계속 쓰인다.
    func test_삭제_예정_항목은_connect_에서_없는_항목이다() throws {
        let fixture = try makeService([apiItem()])
        fixture.vault.contents.delete(id: fixture.vault.contents.visibleItems[0].id, at: clock.now)
        XCTAssertEqual(denialCode(connect(fixture, "dev/api", "GET", ["/items"])), .unknownItem)
        XCTAssertThrowsError(try fixture.service.show("dev/api"))
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // MARK: 포트 어댑터 패턴

    // 상황: 새 대상 종류가 생겨 어댑터 하나를 더한다. 판정 · 조립(AgentService)은 고치지 않는다.
    // 기대: 등록표에 넣고 항목이 그 어댑터를 고르면 그대로 동작한다. 어댑터의 읽기 · 쓰기 판정으로 위임을 대조한다.
    //       판정 · 조립을 고쳐야 한다면 대상 종류가 늘 때마다 진입점 · 위임 판정이 함께 늘어난다.
    func test_판정_조립을_고치지_않고_가짜_어댑터를_등록하면_동작한다() throws {
        let fake = FakeAdapter()
        var draft = ItemDraft(item: VaultItem(environment: "dev", name: "queue", destination: .none, fields: [], inputOrder: [],
                                              adapter: fake.kind))
        draft.addText("토큰", secret, purpose: .secret)
        let fixture = try makeService([draft], extra: [fake]) { contents, verifier in
            verifier.digests["/opt/fake"] = "ffff"
            try contents.registerProgram(kind: fake.kind, displayName: "가짜", path: "/opt/fake", actions: [],
                                         verifier: verifier, approve: { _ in true })
        }
        let output = Collected()
        guard case .success(0)? = connect(fixture, "dev/queue", "peek", ["a"], output: output) else { return XCTFail() }
        XCTAssertEqual(fake.delivered.map(\.action), ["peek"])
        XCTAssertEqual(fake.delivered.first?.arguments, ["a"])
        XCTAssertEqual(output.text(.standardOutput), "peeked")
        XCTAssertEqual(denialCode(connect(fixture, "dev/queue", "push", [])), .writeNotDelegated)
        XCTAssertEqual(fake.delivered.count, 1)
    }

    // 상황: 로그인 항목(계정 · 암호)에 에이전트가 connect 를 부른다(계정 · 토큰을 암호 용도로 둔 Basic 인증 API 등).
    // 기대: 어댑터가 없다고 거부하고, 사유에 고칠 방법(토큰 필드 용도를 시크릿 · 앱키로, Basic 은 basicPassword)을 싣는다(ADR-0059 결정 2).
    // 다른 경로가 없으므로 사유가 다음 행동을 알려야 한다. 타이핑은 앞 앱 대조가 있는 단축키 입력에서만 쓴다.
    // 로그인 종류가 아닌 항목(일반)에는 이 안내를 싣지 않는다. 바꿔도 API 항목이 되지 않는 길을 알리게 된다.
    func test_로그인_항목은_connect_를_받지_않고_API_로_쓰는_길을_사유에_싣는다() throws {
        var general = ItemDraft(item: VaultItem(environment: "dev", name: "설정", destination: .none, fields: [], inputOrder: []))
        general.addText("리전", "kr1", isSecret: false, purpose: .general)
        let fixture = try makeService([try webItem(), general])
        guard case .failure(let denial)? = connect(fixture, "dev/콘솔", "GET", ["/v1"]) else { return XCTFail() }
        XCTAssertEqual(denial.code, .noAdapter)
        for hint in ["토큰 필드의 용도를 시크릿(또는 앱키)으로 바꾼다", "basicPassword", "계정 + 시크릿"] {
            XCTAssertTrue(denial.message.contains(hint), denial.message)
        }
        XCTAssertFalse(denial.message.contains(fixtureValue(1)) || denial.message.contains("dummy-user"), denial.message)
        guard case .failure(let other)? = connect(fixture, "dev/설정", "GET", ["/v1"]) else { return XCTFail() }
        XCTAssertEqual(other.code, .noAdapter)
        XCTAssertFalse(other.message.contains("basicPassword"), other.message)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // 상황: 에이전트가 옵션을 항목 이름 뒤(경로 뒤)에 둔다: nook secrets connect dev/api POST /items --body.
    // 기대: 항목 뒤는 모두 동작 · 인자라 옵션으로 읽지 않는다. 경로 뒤 인자가 --로 시작하면 옵션을 항목 이름 앞으로 옮기라는 사유로 거부한다(ADR-0059 결정 2).
    // 「형식이 다르다」만 알리면 에이전트가 고칠 자리를 모르고 다른 길을 찾는다.
    func test_경로_뒤에_둔_옵션은_항목_이름_앞으로_옮기라고_거부한다() throws {
        let fixture = try makeService([apiItem()])
        for option in [["--body"], ["--auth-scheme", "{}"], ["--whatever"]] {
            guard case .failure(let denial)? = connect(fixture, "dev/api", "GET", ["/items"] + option) else { return XCTFail("\(option)") }
            XCTAssertEqual(denial.code, .badRequest)
            XCTAssertTrue(denial.message.contains("옵션(--auth-scheme · --body)은 항목 이름 앞에 둔다: nook secrets connect [옵션] <항목> <메서드> </경로>"),
                          denial.message)
        }
        guard case .failure(let extra)? = connect(fixture, "dev/api", "GET", ["/items", "more"]) else { return XCTFail() }
        XCTAssertFalse(extra.message.contains("항목 이름 앞"), extra.message)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // MARK: 출력 가림 (실제 자식 프로세스)

    // 상황: 등록한 프로그램이 표준 입력으로 받은 값을 그대로 찍고, 사전 조건 실패 사유에도 값을 섞는다.
    // 기대: 에이전트가 받는 출력과 알림 사유에서 값이 가려진다. 가리지 않으면 값이 대화 · 알림에 남는다.
    func test_어댑터_출력과_사전_조건_사유의_값은_가린다() throws {
        let echo = directory.appendingPathComponent("echo-input").path
        let tempfail = directory.appendingPathComponent("tempfail").path
        FileManager.default.createFile(atPath: echo, contents: Data("#!/bin/sh\ncat\n".utf8), attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: tempfail, contents: Data("#!/bin/sh\nread line\necho \"fail $line\" >&2\nexit 75\n".utf8),
                                       attributes: [.posixPermissions: 0o755])
        let verifier = SystemExecutableVerifier()
        var contents = VaultContents()
        var echoItem = programItem()
        echoItem.item.adapter = AdapterKind(rawValue: "echo")
        var failItem = ItemDraft(item: VaultItem(environment: "prod", name: "fail", destination: .none, fields: [], inputOrder: [],
                                                 adapter: AdapterKind(rawValue: "tempfail")))
        failItem.addText("토큰", secret, purpose: .secret)
        try contents.save(echoItem)
        try contents.save(failItem)
        for (kind, path) in [("echo", echo), ("tempfail", tempfail)] {
            try contents.registerProgram(kind: AdapterKind(rawValue: kind), displayName: kind, path: path,
                                         actions: [RegisteredAction(name: "run", access: .read)], verifier: verifier, approve: { _ in true })
        }
        let runner = ChildProcessRunner(terminationGrace: 1)
        let events = RecordedEvents()
        let service = AgentService(vault: FakeAgentVault(contents: contents, isOpen: true),
                                   port: AdapterPort(adapters: [], programAdapter: { ProgramAdapter(registration: $0, runner: runner) },
                                                     verifier: verifier),
                                   events: events, originals: RemainingOriginals(url: directory.appendingPathComponent("remaining.json")))
        for (item, expected) in [("prod/deploy", Int32(0)), ("prod/fail", Int32(75))] {
            let output = Collected()
            let lock = NSLock()
            let done = expectation(description: item)
            var code: Int32?
            service.connect(AgentConnectRequest(item: item, action: "run", arguments: [], workingDirectory: directory.path),
                            callerPID: 1, output: { stream, data in lock.lock(); output.data[stream, default: Data()] += data; lock.unlock() },
                            completion: { result in if case .success(let value) = result { code = value }; done.fulfill() })
            wait(for: [done], timeout: 10)
            XCTAssertEqual(code, expected)
            let all = output.text(.standardOutput) + output.text(.standardError)
            XCTAssertFalse(all.contains(appKey) || all.contains(secret), item)
        }
        XCTAssertTrue(events.preconditions.first?.reason.hasPrefix("fail ") == true)
        XCTAssertTrue(events.preconditions.first?.reason.contains("***") == true)
        XCTAssertFalse(events.preconditions.first?.reason.contains(secret) == true)
    }

    // 상황: 실제 시스템 실행 파일과 사람이 만든 스크립트를 확인한다.
    // 기대: /usr/bin/curl · /usr/bin/ssh 는 Apple 서명 요건을 통과하고, 스크립트는 통과하지 않으며 해시는 내용의 SHA-256 이다.
    func test_시스템_실행_파일은_Apple_서명으로_사람이_만든_파일은_해시로_확인한다() throws {
        let verifier = SystemExecutableVerifier()
        XCTAssertTrue(verifier.isAppleSigned(APIAdapter.defaultExecutable))
        XCTAssertTrue(verifier.isAppleSigned(SSHAdapter.defaultExecutable))
        let script = directory.appendingPathComponent("script").path
        FileManager.default.createFile(atPath: script, contents: Data("abc".utf8), attributes: [.posixPermissions: 0o755])
        XCTAssertFalse(verifier.isAppleSigned(script))
        XCTAssertEqual(try verifier.sha256(ofFileAt: script), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}

/// 판정 · 조립이 모르는 가짜 어댑터. peek 은 읽기, 그 밖은 쓰기다.
final class FakeAdapter: CredentialAdapter {
    let kind = AdapterKind(rawValue: "fake-queue")
    private(set) var delivered: [DeliveryRequest] = []

    func access(of request: DeliveryRequest) throws -> Access {
        request.action == "peek" ? .read : .write
    }

    func deliver(_ request: DeliveryRequest, context: DeliveryContext, output: @escaping (AgentOutputStream, Data) -> Void,
                 completion: @escaping (Result<DeliveryOutcome, AdapterRejection>) -> Void) throws -> CommandHandle {
        delivered.append(request)
        output(.standardOutput, Data("peeked".utf8))
        completion(.success(DeliveryOutcome(exitCode: 0, accepted: true)))
        return FakeRunner.Handle()
    }
}

/// 어댑터 테스트의 실행기. 터널(-N)은 끝내기 전까지 열려 있고, 그 밖은 정해 둔 출력 · 종료 코드로 바로 끝난다.
/// curl 실행이면 표준 에러 끝에 HTTP 상태 줄을 쓴다(실제 curl 의 write-out 과 같은 모양).
final class ScriptedRunner: CommandRunning {
    private(set) var launches: [CommandLaunch] = []
    /// 끝낸(terminate) 실행의 순번.
    private(set) var terminated: [Int] = []
    var exitCode: Int32 = 0
    var httpStatus = 200
    var standardError = Data()
    var onLaunch: ((CommandLaunch) -> Void)?

    private final class Handle: CommandHandle {
        let action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        func terminate() { action() }
    }

    func start(_ launch: CommandLaunch, output: @escaping (AgentOutputStream, Data) -> Void,
               completion: @escaping (Int32) -> Void) throws -> CommandHandle {
        let index = launches.count
        launches.append(launch)
        onLaunch?(launch)
        if launch.arguments.contains("-N") {
            return Handle { [weak self] in
                self?.terminated.append(index)
                completion(143)
            }
        }
        if !standardError.isEmpty { output(.standardError, standardError) }
        if launch.executable == APIAdapter.defaultExecutable {
            output(.standardError, Data("\(CurlConfig.statusMarker)\(httpStatus)\n".utf8))
        }
        completion(exitCode)
        return Handle {}
    }
}
