import XCTest
@testable import NookCore

/// 에이전트 요청 처리 (ADR-0053 「흐름」 에이전트 실행, 「결정과 근거」 값을 돌려주는 요청을 두지 않는다, #1468).
final class AgentServiceTests: XCTestCase {
    private let clock = TestClock()
    private var directory: URL!
    private var tool: String!
    private var other: String!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nook-agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = URL(fileURLWithPath: CommandResolver.realPath(base.path)!)
        tool = directory.appendingPathComponent("tool").path
        other = directory.appendingPathComponent("other").path
        for path in [tool!, other!] {
            FileManager.default.createFile(atPath: path, contents: Data("#!/bin/false\n".utf8), attributes: [.posixPermissions: 0o755])
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func item(name: String = "api", environment: String = "dev", commands: [AllowedCommand]? = nil) -> VaultItem {
        VaultItem(environment: environment, name: name, destination: .none,
                  fields: [.init(name: "token", value: fixtureValue(1), isSecret: true),
                           .init(name: "아이디", value: "dummy-user", isSecret: false, environmentName: "USER_ID")],
                  inputOrder: [], allowedCommands: commands ?? [AllowedCommand(executable: tool, argumentPrefix: ["get"])])
    }

    private func request(_ reference: String = "dev/api", _ command: [String]? = nil) -> AgentRunRequest {
        AgentRunRequest(item: reference, command: command ?? ["tool", "get", "x"],
                        environment: ["PATH": directory.path, "HOME": "/home/agent"], workingDirectory: directory.path)
    }

    private struct Fixture {
        let vault: FakeAgentVault
        let runner: FakeRunner
        let events: RecordedEvents
        let service: AgentService
    }

    private func makeService(_ items: [VaultItem], open: Bool = true) -> Fixture {
        let vault = FakeAgentVault(contents: VaultContents(items: items), isOpen: open)
        let runner = FakeRunner()
        let events = RecordedEvents()
        let service = AgentService(vault: vault, approvals: ItemApprovals(now: { [clock] in clock.now }), runner: runner,
                                   events: events, originals: RemainingOriginals(url: directory.appendingPathComponent("remaining.json")),
                                   now: { [clock] in clock.now })
        return Fixture(vault: vault, runner: runner, events: events, service: service)
    }

    private func run(_ fixture: Fixture, _ request: AgentRunRequest) -> Result<Int32, AgentService.Denial>? {
        var result: Result<Int32, AgentService.Denial>?
        fixture.service.run(request, callerPID: 42, output: { _, _ in }, completion: { result = $0 })
        return result
    }

    // 허용 목록 밖 명령은 사람에게 지문을 묻기 전에 거부한다. 묻고 나서 거부하면 사람이 승인한 것이 쓸모없고 요청마다 지문이 뜬다.
    func test_허용_목록_밖_명령은_지문을_묻지_않고_거부한다() {
        let fixture = makeService([item()])
        guard case .failure(let denial)? = run(fixture, request("dev/api", ["other"])) else { return XCTFail() }
        XCTAssertEqual(denial.code, .notAllowed)
        XCTAssertEqual(fixture.vault.confirmReasons, [])
        XCTAssertTrue(fixture.runner.launches.isEmpty)
        XCTAssertEqual(fixture.events.denied.map(\.reason), ["not-allowed"])
    }

    // 인자 앞부분 밖의 하위 명령도 허용 목록 밖이다.
    func test_인자_앞부분이_다른_하위_명령은_거부한다() {
        let fixture = makeService([item()])
        guard case .failure(let denial)? = run(fixture, request("dev/api", ["tool", "config", "view"])) else { return XCTFail() }
        XCTAssertEqual(denial.code, .notAllowed)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }

    // 승인이 없으면 지문을 묻고, 사람이 무엇을 승인하는지 알도록 이유 문구에 항목과 명령을 보인다.
    func test_승인이_없으면_항목과_명령을_보이며_지문을_묻는다() {
        let fixture = makeService([item()])
        guard case .success(0)? = run(fixture, request()) else { return XCTFail() }
        XCTAssertEqual(fixture.vault.confirmReasons.count, 1)
        let reason = fixture.vault.confirmReasons[0]
        XCTAssertTrue(reason.contains("dev/api"), reason)
        XCTAssertTrue(reason.contains("\(tool!) get x"), reason)
    }

    // 승인 윈도우 안에서는 같은 항목을 다시 써도 묻지 않고, 15분이 지나면 다시 묻는다.
    func test_항목_승인은_15분_동안_지문을_다시_묻지_않는다() {
        let fixture = makeService([item()])
        _ = run(fixture, request())
        clock.advance(14 * 60)
        _ = run(fixture, request())
        XCTAssertEqual(fixture.vault.confirmReasons.count, 1)
        clock.advance(60)
        _ = run(fixture, request())
        XCTAssertEqual(fixture.vault.confirmReasons.count, 2)
        XCTAssertEqual(fixture.runner.launches.count, 3)
    }

    // 승인은 항목마다다. 한 항목을 승인했다고 다른 항목을 지문 없이 쓰지 않는다.
    func test_다른_항목은_따로_승인받는다() {
        let fixture = makeService([item(), item(name: "db")])
        _ = run(fixture, request("dev/api"))
        _ = run(fixture, request("dev/db"))
        XCTAssertEqual(fixture.vault.confirmReasons.count, 2)
    }

    // 사람이 지문 확인을 취소하면 실행하지 않는다.
    func test_지문_확인을_취소하면_실행하지_않는다() {
        let fixture = makeService([item()])
        fixture.vault.confirmFailure = EnclaveFailure.cancelled
        guard case .failure(let denial)? = run(fixture, request()) else { return XCTFail() }
        XCTAssertEqual(denial.code, .approvalFailed)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
        XCTAssertEqual(fixture.events.denied.map(\.reason), ["approval-failed"])
    }

    // 금고가 잠겨 있으면 허용 목록을 읽으려면 금고를 열어야 한다. 지문 한 번으로 금고를 열고 그 항목까지 승인한다.
    func test_금고가_잠겨_있으면_지문_한_번으로_금고를_열고_항목을_승인한다() {
        let fixture = makeService([item()], open: false)
        guard case .success? = run(fixture, request()) else { return XCTFail() }
        XCTAssertEqual(fixture.vault.confirmReasons.count, 1)
        XCTAssertTrue(fixture.vault.confirmReasons[0].contains("dev/api"))
        _ = run(fixture, request())
        XCTAssertEqual(fixture.vault.confirmReasons.count, 1)
    }

    // 잠긴 금고를 열었는데 목록 밖 명령이면 실행하지 않고 항목도 승인하지 않는다. 다음 허용 명령은 다시 묻는다.
    func test_잠긴_금고를_연_뒤에도_목록_밖_명령은_거부하고_승인하지_않는다() {
        let fixture = makeService([item()], open: false)
        guard case .failure(let denial)? = run(fixture, request("dev/api", ["other"])) else { return XCTFail() }
        XCTAssertEqual(denial.code, .notAllowed)
        _ = run(fixture, request())
        XCTAssertEqual(fixture.vault.confirmReasons.count, 2)
    }

    // 칸 값은 명령의 환경 변수로만 들어간다. 호출자의 환경 · 작업 디렉토리는 그대로 넘기고, 가릴 값으로 칸 값을 준다.
    func test_칸_값은_환경_변수로_넣고_가릴_값으로_넘긴다() {
        let fixture = makeService([item()])
        _ = run(fixture, request())
        let launch = fixture.runner.launches[0]
        XCTAssertEqual(launch.executable, tool)
        XCTAssertEqual(launch.arguments, ["get", "x"])
        XCTAssertEqual(launch.workingDirectory, directory.path)
        XCTAssertEqual(launch.environment["TOKEN"], fixtureValue(1))
        XCTAssertEqual(launch.environment["USER_ID"], "dummy-user")
        XCTAssertEqual(launch.environment["HOME"], "/home/agent")
        XCTAssertEqual(Set(launch.secrets), [Data(fixtureValue(1).utf8), Data("dummy-user".utf8)])
    }

    // 응답 · 사용 기록 · 거부 사유 어디에도 칸 값이 없어야 에이전트 대화에 값이 남지 않는다.
    func test_응답과_사용_기록과_거부_사유에_값이_없다() throws {
        let fixture = makeService([item(), item(name: "api", environment: "prod")])
        var texts: [String] = []
        for request in [request(), request("dev/api", ["other"]), request("api"), request("없음"), request("dev/api", ["missing"])] {
            switch run(fixture, request) {
            case .failure(let denial)?: texts.append(denial.message)
            case .success(let code)?: texts.append("\(code)")
            case nil: break
            }
        }
        texts += try fixture.service.fields("dev/api").map { "\($0.name) \($0.environmentName ?? "")" }
        let entries = fixture.events.started + fixture.events.finished + fixture.events.denied
        texts += try entries.map { String(decoding: try $0.jsonLine(), as: UTF8.self) }
        texts += fixture.runner.launches.map(\.description)
        XCTAssertEqual(entries.count, 6)
        for text in texts {
            XCTAssertFalse(text.contains(fixtureValue(1)), text)
            XCTAssertFalse(text.contains("dummy-user"), text)
        }
    }

    // 실행이 끝나면 시각 · 항목 · 명령 경로 · 허용 · 종료 코드 · 호출 pid 를 기록한다. 시작은 알림만 띄운다.
    func test_실행은_시작과_끝을_알리고_끝에_종료_코드를_기록한다() {
        let fixture = makeService([item()])
        fixture.runner.exitCode = 3
        guard case .success(3)? = run(fixture, request()) else { return XCTFail() }
        XCTAssertEqual(fixture.events.started, [UsageEntry(time: clock.now, item: "dev/api", command: tool, decision: .allowed, callerPID: 42)])
        XCTAssertEqual(fixture.events.finished, [UsageEntry(time: clock.now, item: "dev/api", command: tool, decision: .allowed,
                                                            exitCode: 3, callerPID: 42)])
    }

    // 「환경/이름」이 맞으면 그 항목, 아니면 이름이 하나뿐일 때 그 항목이다. 이름이 여럿이면 고르지 않는다.
    func test_항목은_환경과_이름_또는_유일한_이름으로_찾는다() throws {
        let fixture = makeService([item(), item(name: "api", environment: "prod"), item(name: "db")])
        XCTAssertEqual(try fixture.service.fields("prod/api").count, 2)
        XCTAssertEqual(try fixture.service.fields("db").count, 2)
        XCTAssertThrowsError(try fixture.service.fields("api")) { XCTAssertEqual(($0 as? AgentService.Denial)?.code, .ambiguousItem) }
        XCTAssertThrowsError(try fixture.service.fields("없음")) { XCTAssertEqual(($0 as? AgentService.Denial)?.code, .unknownItem) }
    }

    // 칸 이름 목록은 승인 없이 이름과 환경 변수 이름만 준다. 값은 없다.
    func test_칸_이름_목록은_승인_없이_이름만_준다() throws {
        let fixture = makeService([item()])
        XCTAssertEqual(try fixture.service.fields("dev/api"),
                       [AgentField(name: "token", environmentName: "TOKEN"), AgentField(name: "아이디", environmentName: "USER_ID")])
        XCTAssertEqual(fixture.vault.confirmReasons, [])
    }

    // PATH 에서 찾지 못한 명령은 실행할 수 없으니 금고를 열기 전에 거부한다.
    func test_찾지_못한_명령은_금고를_열기_전에_거부한다() {
        let fixture = makeService([item()], open: false)
        guard case .failure(let denial)? = run(fixture, request("dev/api", ["missing"])) else { return XCTFail() }
        XCTAssertEqual(denial.code, .commandNotFound)
        XCTAssertEqual(fixture.vault.confirmReasons, [])
    }

    // 환경 변수 이름이 없는 칸이 있는 항목(검사 전 금고)은 값을 빼고 돌리지 않고 거부한다.
    func test_환경_변수_이름이_없는_칸이_있으면_실행하지_않는다() {
        var bare = item()
        bare.fields.append(.init(name: "인증 코드", value: fixtureValue(2), isSecret: true))
        let fixture = makeService([bare])
        guard case .failure(let denial)? = run(fixture, request()) else { return XCTFail() }
        XCTAssertEqual(denial.code, .missingEnvironmentName)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
    }
}

/// 실제 지문 잠금(가짜 보안 칩)으로 여는 금고. 잠겨 있을 때 지문 한 번 · 이유 문구가 보안 칩까지 가는지 본다.
final class LockedVaultAgentTests: XCTestCase {
    private let clock = TestClock()

    // 금고가 잠겨 있으면 보안 칩 키를 한 번만 쓰고, 지문 대화상자의 이유 문구가 에이전트 요청을 보인다.
    func test_잠긴_금고의_에이전트_요청은_보안_칩_지문을_한_번_묻는다() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-agent-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let enclave = FakeEnclave()
        let lock = VaultLock(store: enclave, now: { [clock] in clock.now })
        let vault = VaultFile(url: directory.appendingPathComponent("vault.nook"), keySource: lock)
        try lock.create(vault, try lock.prepareNewVault())
        for name in ["api", "db"] {
            try vault.update { try $0.save(VaultItem(environment: "dev", name: name, destination: .none,
                                                     fields: [.init(name: "token", value: fixtureValue(1), isSecret: true)],
                                                     inputOrder: [], allowedCommands: [AllowedCommand(executable: "/bin/echo")])) }
        }
        lock.lock()

        let runner = FakeRunner()
        let service = AgentService(vault: LockedVault(vault: vault, lock: lock), approvals: ItemApprovals(now: { [clock] in clock.now }),
                                   runner: runner, events: RecordedEvents(),
                                   originals: RemainingOriginals(url: directory.appendingPathComponent("remaining.json")),
                                   now: { [clock] in clock.now })
        var result: Result<Int32, AgentService.Denial>?
        service.run(AgentRunRequest(item: "dev/api", command: ["echo", "hi"], environment: ["PATH": "/bin"], workingDirectory: "/"),
                    callerPID: 1, output: { _, _ in }, completion: { result = $0 })
        guard case .success? = result else { return XCTFail("\(String(describing: result))") }
        XCTAssertEqual(enclave.uses, 1)
        XCTAssertEqual(enclave.reasons.count, 1)
        XCTAssertTrue(enclave.reasons[0]?.contains("dev/api · /bin/echo hi") == true)
        if case .unlocked = lock.state {} else { XCTFail("금고가 열려야 한다") }

        // 같은 항목은 승인 윈도우 안이라 묻지 않는다.
        service.run(AgentRunRequest(item: "dev/api", command: ["echo", "again"], environment: ["PATH": "/bin"], workingDirectory: "/"),
                    callerPID: 1, output: { _, _ in }, completion: { result = $0 })
        XCTAssertEqual(enclave.uses, 1)

        // 금고가 열려 있어도 승인받지 않은 항목은 지문을 다시 묻는다. 금고 윈도우가 항목 승인을 대신하지 않는다.
        service.run(AgentRunRequest(item: "dev/db", command: ["echo", "hi"], environment: ["PATH": "/bin"], workingDirectory: "/"),
                    callerPID: 1, output: { _, _ in }, completion: { result = $0 })
        guard case .success? = result else { return XCTFail("\(String(describing: result))") }
        XCTAssertEqual(enclave.uses, 2)
        XCTAssertTrue(enclave.reasons[1]?.contains("dev/db") == true)
    }
}

final class FakeAgentVault: AgentVault {
    var contents: VaultContents
    var isOpen: Bool
    var confirmFailure: Error?
    private(set) var confirmReasons: [String] = []

    init(contents: VaultContents, isOpen: Bool) {
        self.contents = contents
        self.isOpen = isOpen
    }

    func open(reason: String) throws -> VaultContents {
        isOpen ? contents : try confirm(reason: reason)
    }

    func confirm(reason: String) throws -> VaultContents {
        confirmReasons.append(reason)
        if let confirmFailure { throw confirmFailure }
        isOpen = true
        return contents
    }
}

final class FakeRunner: CommandRunning {
    private(set) var launches: [CommandLaunch] = []
    var exitCode: Int32 = 0

    final class Handle: CommandHandle {
        var terminated = false
        func terminate() { terminated = true }
    }

    func start(_ launch: CommandLaunch, output: @escaping (AgentOutputStream, Data) -> Void,
               completion: @escaping (Int32) -> Void) throws -> CommandHandle {
        launches.append(launch)
        completion(exitCode)
        return Handle()
    }
}

final class RecordedEvents: AgentEvents {
    private(set) var started: [UsageEntry] = []
    private(set) var finished: [UsageEntry] = []
    private(set) var denied: [UsageEntry] = []
    private(set) var listed: [UsageEntry] = []
    /// 원본을 지울지 물은 실행: 물은 파일 키 목록과 명령 경로.
    private(set) var worked: [(offers: [RemainingOriginals.Offer], command: String)] = []

    func started(_ entry: UsageEntry) { started.append(entry) }
    func finished(_ entry: UsageEntry) { finished.append(entry) }
    func denied(_ entry: UsageEntry) { denied.append(entry) }
    func listed(_ entry: UsageEntry) { listed.append(entry) }
    func fileKeysWorked(_ offers: [RemainingOriginals.Offer], command: String) { worked.append((offers, command)) }
}
