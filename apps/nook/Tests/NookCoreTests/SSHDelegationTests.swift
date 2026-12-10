import XCTest
@testable import NookCore

/// 파일 키 항목의 SSH 위임과 항목 목록 (ADR-0053 「결정과 근거」 SSH 위임, #1483).
final class SSHDelegationTests: XCTestCase {
    private let clock = TestClock()
    private var directory: URL!
    private var tool: String!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nook-ssh-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = URL(fileURLWithPath: CommandResolver.realPath(base.path)!)
        tool = directory.appendingPathComponent("ssh").path
        FileManager.default.createFile(atPath: tool, contents: Data("#!/bin/false\n".utf8), attributes: [.posixPermissions: 0o755])
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func serverItem(_ delegation: SSHDelegation? = nil, memo: String? = nil) -> VaultItem {
        VaultItem(environment: "prod", name: "bastion", destination: .none,
                  fields: [.file(name: "PEM", contents: dummyKeyFile(), fileName: "bastion.pem"),
                           .init(name: "token", value: fixtureValue(7), isSecret: true)],
                  inputOrder: [], allowedCommands: [AllowedCommand(executable: tool)], memo: memo, sshDelegation: delegation)
    }

    private func apiItem() -> VaultItem {
        VaultItem(environment: "dev", name: "api", destination: .none,
                  fields: [.init(name: "token", value: fixtureValue(8), isSecret: true)],
                  inputOrder: [], allowedCommands: [AllowedCommand(executable: tool)])
    }

    private struct Fixture {
        let vault: FakeAgentVault
        let runner: FakeRunner
        let events: RecordedEvents
        let approvals: ItemApprovals
        let service: AgentService
    }

    private func makeService(_ items: [VaultItem], open: Bool = true) -> Fixture {
        let vault = FakeAgentVault(contents: VaultContents(items: items), isOpen: open)
        let runner = FakeRunner()
        let events = RecordedEvents()
        let approvals = ItemApprovals(now: { [clock] in clock.now })
        let service = AgentService(vault: vault, approvals: approvals, runner: runner,
                                   events: events, keyFiles: RunKeyFiles(root: directory.appendingPathComponent("run")),
                                   originals: RemainingOriginals(url: directory.appendingPathComponent("remaining.json")),
                                   now: { [clock] in clock.now })
        return Fixture(vault: vault, runner: runner, events: events, approvals: approvals, service: service)
    }

    private func run(_ fixture: Fixture, _ reference: String = "prod/bastion", write: Bool = false) -> Result<Int32, AgentService.Denial>? {
        var result: Result<Int32, AgentService.Denial>?
        let request = AgentRunRequest(item: reference, command: ["ssh", "-i", "{{PEM}}", "host", "uptime"],
                                      environment: ["PATH": directory.path], workingDirectory: directory.path,
                                      write: write ? true : nil)
        fixture.service.run(request, callerPID: 9, output: { _, _ in }, completion: { result = $0 })
        return result
    }

    // 상황: #1483 이전 앱이 저장한 PEM 항목(SSH 위임 키가 없다)을 새 앱이 연다.
    // 기대: 조회는 켜지고 쓰기는 꺼진 기본으로 읽는다. 조회까지 꺼지면 지금까지 되던 디버깅이 업데이트만으로 막힌다.
    func test_위임을_정한_적_없는_이전_PEM_항목은_조회만_켜진_기본으로_읽는다() throws {
        let encoded = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(serverItem())) as! [String: Any]
        XCTAssertNil(encoded["sshDelegation"], "위임을 정하지 않은 항목은 키를 쓰지 않는다")
        let item = try JSONDecoder().decode(VaultItem.self, from: try JSONSerialization.data(withJSONObject: encoded))
        XCTAssertEqual(item.delegation, SSHDelegation(read: true, writeUntil: nil))
        XCTAssertFalse(item.delegation.writeAllowed(at: clock.now))

        let fixture = makeService([item])
        guard case .success? = run(fixture) else { return XCTFail("기본 위임에서 조회 실행이 돼야 한다") }
    }

    // 상황: 사람이 등록 화면에서 「조회 · 터널링」을 끈 PEM 항목으로 AI 가 조회 명령을 보낸다.
    // 기대: 지문을 묻지 않고 거부하고, 사람이 켜는 자리를 사유에 보인다. 묻고 나서 거부하면 사람의 확인이 쓸모없다.
    func test_조회가_꺼진_PEM_항목은_지문을_묻지_않고_조회를_거부한다() {
        let fixture = makeService([serverItem(SSHDelegation(read: false))])
        guard case .failure(let denial)? = run(fixture) else { return XCTFail() }
        XCTAssertEqual(denial.code, .readNotDelegated)
        XCTAssertTrue(denial.message.contains("조회 위임이 꺼져 있다"), denial.message)
        XCTAssertTrue(denial.message.contains("SSH 위임"), denial.message)
        XCTAssertEqual(fixture.vault.confirmReasons, [])
        XCTAssertTrue(fixture.runner.launches.isEmpty)
        XCTAssertEqual(fixture.events.denied.map(\.reason), ["read-not-delegated"])
    }

    // 상황: 금고가 잠긴 채 조회가 꺼진 PEM 항목으로 조회가 온다. 위임은 금고 안에 있어 지문 한 번으로 연 뒤에야 본다.
    // 기대: 연 뒤에도 거부하고 항목을 승인하지 않는다. 승인하면 다음 요청이 지문 없이 지나간다.
    func test_잠긴_금고를_연_뒤에도_조회가_꺼져_있으면_거부하고_승인하지_않는다() {
        let item = serverItem(SSHDelegation(read: false))
        let fixture = makeService([item], open: false)
        guard case .failure(let denial)? = run(fixture) else { return XCTFail() }
        XCTAssertEqual(denial.code, .readNotDelegated)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
        XCTAssertFalse(fixture.approvals.isApproved(item.id))
    }

    // 상황: 사람이 쓰기를 켜지 않았거나 켠 지 30분이 지났는데 AI 가 nook run --write 를 보낸다.
    // 기대: 지문을 묻지 않고 거부하고, 사람에게 쓰기 체크를 요청하라고 사유에 보인다.
    func test_쓰기가_꺼졌거나_30분이_지나면_쓰기_실행을_거부한다() {
        var granted = SSHDelegation.default
        granted.grantWrite(at: clock.now)
        for delegation in [SSHDelegation.default, SSHDelegation(read: true, writeUntil: clock.now.addingTimeInterval(-1))] {
            let fixture = makeService([serverItem(delegation)])
            guard case .failure(let denial)? = run(fixture, write: true) else { return XCTFail("\(delegation)") }
            XCTAssertEqual(denial.code, .writeNotDelegated)
            XCTAssertTrue(denial.message.contains("쓰기 위임이 꺼져 있다"), denial.message)
            XCTAssertTrue(denial.message.contains("지문"), denial.message)
            XCTAssertEqual(fixture.vault.confirmReasons, [])
            XCTAssertTrue(fixture.runner.launches.isEmpty)
        }

        let fixture = makeService([serverItem(granted)])
        clock.advance(SSHDelegation.writeWindow - 1)
        guard case .success? = run(fixture, write: true) else { return XCTFail("30분 안에서는 실행돼야 한다") }
        clock.advance(1)
        guard case .failure(let denial)? = run(fixture, write: true) else { return XCTFail("30분이 지나면 거부해야 한다") }
        XCTAssertEqual(denial.code, .writeNotDelegated)
    }

    // 상황: 쓰기가 켜진 동안 AI 가 쓰기 실행을 잇달아 보낸다. 같은 항목의 조회 승인 윈도우(15분)는 열려 있다.
    // 기대: 쓰기 실행마다 지문을 받는다. 승인 윈도우로 지나가면 사람이 한 번 확인한 뒤 AI 가 서버를 마음대로 바꾼다.
    // 쓰기 실행의 지문이 조회 승인을 열지도 않고, 알림 · 기록에 쓰기로 남는다.
    func test_쓰기_실행은_승인_윈도우와_상관없이_실행마다_지문을_받는다() {
        var granted = SSHDelegation.default
        granted.grantWrite(at: clock.now)
        let fixture = makeService([serverItem(granted)])
        _ = run(fixture)
        XCTAssertEqual(fixture.vault.confirmReasons.count, 1, "조회 승인")

        guard case .success? = run(fixture, write: true), case .success? = run(fixture, write: true) else { return XCTFail() }
        XCTAssertEqual(fixture.vault.confirmReasons.count, 3)
        guard fixture.vault.confirmReasons.count == 3 else { return }
        XCTAssertTrue(fixture.vault.confirmReasons[1].contains("쓰기"), fixture.vault.confirmReasons[1])
        XCTAssertTrue(fixture.vault.confirmReasons[1].contains("prod/bastion"), fixture.vault.confirmReasons[1])
        XCTAssertEqual(fixture.runner.launches.count, 3)
        XCTAssertEqual(fixture.events.started.map(\.action), [nil, .write, .write])
        XCTAssertEqual(fixture.events.finished.map(\.action), [nil, .write, .write])

        // 사람이 지문을 취소하면 쓰기 실행은 하지 않는다.
        fixture.vault.confirmFailure = EnclaveFailure.cancelled
        guard case .failure(let denial)? = run(fixture, write: true) else { return XCTFail() }
        XCTAssertEqual(denial.code, .approvalFailed)
        XCTAssertEqual(fixture.events.denied.last?.action, .write)
    }

    // 상황: 금고가 잠긴 채 쓰기가 켜진 PEM 항목으로 쓰기 실행이 온다.
    // 기대: 지문 한 번으로 금고를 열고 실행하되, 그 지문이 조회 승인을 열지 않아 다음 조회는 다시 지문을 묻는다.
    func test_잠긴_금고에서_쓰기_실행의_지문은_조회_승인을_열지_않는다() {
        var granted = SSHDelegation.default
        granted.grantWrite(at: clock.now)
        let fixture = makeService([serverItem(granted)], open: false)
        guard case .success? = run(fixture, write: true) else { return XCTFail() }
        XCTAssertEqual(fixture.vault.confirmReasons.count, 1)
        _ = run(fixture)
        XCTAssertEqual(fixture.vault.confirmReasons.count, 2)
    }

    // 상황: AI 가 파일 키가 없는 항목(API 토큰)에 --write 를 붙인다.
    // 기대: 쓰기 위임은 파일 키 항목에만 있어 거부한다. --write 없는 조회 실행은 위임과 상관없이 지금과 같다.
    func test_파일_키가_없는_항목은_쓰기_실행을_거부하고_조회는_위임을_보지_않는다() {
        let fixture = makeService([apiItem()])
        guard case .failure(let denial)? = run(fixture, "dev/api", write: true) else { return XCTFail() }
        XCTAssertEqual(denial.code, .writeNotDelegated)
        XCTAssertTrue(fixture.runner.launches.isEmpty)
        guard case .success? = run(fixture, "dev/api") else { return XCTFail() }
    }

    // 상황: AI 가 디버깅을 시작하며 nook list 로 쓸 수 있는 항목을 본다.
    // 기대: 항목 이름 · 키 이름 · 환경 변수 이름 · 메모 · SSH 위임 상태가 보이고, 칸 값과 파일 키 내용은 응답 어디에도 없다.
    // 값이 섞이면 AI 의 대화 기록에 자격이 남는다. 사용 기록에는 list 로 한 줄 남는다.
    func test_항목_목록은_이름_메모_위임_상태만_싣고_값은_싣지_않는다() throws {
        var granted = SSHDelegation(read: false)
        granted.grantWrite(at: clock.now)
        let fixture = makeService([serverItem(granted, memo: "ubuntu@10.0.0.5 · 조회는 journalctl"), apiItem()])
        clock.advance(10 * 60)
        let listed = try fixture.service.list(callerPID: 9)

        let body = String(decoding: try JSONEncoder().encode(listed), as: UTF8.self)
        let rendered = AgentListing.render(listed)
        for output in [body, rendered] {
            for secret in [fixtureValue(7), fixtureValue(8), fixtureValue(11), dummyKeyFile().base64EncodedString()] {
                XCTAssertFalse(output.contains(secret), output)
            }
        }
        XCTAssertEqual(listed.map(\.reference), ["dev/api", "prod/bastion"])
        let server = listed[1]
        XCTAssertEqual(server.fields.map(\.name), ["PEM", "token"])
        XCTAssertEqual(server.fields[0].isFile, true)
        XCTAssertEqual(server.memo, "ubuntu@10.0.0.5 · 조회는 journalctl")
        XCTAssertEqual(server.ssh, AgentListedDelegation(read: false, writeMinutesLeft: 20))
        XCTAssertNil(listed[0].ssh, "파일 키가 없는 항목에는 SSH 위임이 없다")
        XCTAssertTrue(rendered.contains("SSH 위임: 조회 끔 · 쓰기 켬(남은 20분)"), rendered)
        XCTAssertTrue(rendered.contains("{{PEM}}"), rendered)

        XCTAssertEqual(fixture.events.listed.map(\.action), [.list])
        XCTAssertEqual(fixture.events.listed.map(\.item), ["*"])
    }

    // 상황: 금고가 잠긴 채 nook list 가 온다.
    // 기대: 금고를 여는 지문만 묻는다. 사람이 취소하면 거부하고 거부 기록을 남긴다.
    func test_잠긴_금고의_항목_목록은_지문으로_열고_취소하면_거부한다() throws {
        let fixture = makeService([serverItem()], open: false)
        fixture.vault.confirmFailure = EnclaveFailure.cancelled
        XCTAssertThrowsError(try fixture.service.list()) { error in
            XCTAssertEqual((error as? AgentService.Denial)?.code, .approvalFailed)
        }
        XCTAssertEqual(fixture.events.denied.map(\.action), [.list])
        fixture.vault.confirmFailure = nil
        XCTAssertEqual(try fixture.service.list().map(\.reference), ["prod/bastion"])
        XCTAssertEqual(fixture.vault.confirmReasons.count, 2)
    }
}

/// 등록 화면의 SSH 위임 체크 (#1483).
final class SSHDelegationFormTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func fileForm() throws -> RegisterForm {
        var form = RegisterForm.new
        form.name = "bastion"
        try form.addFileKey(contents: dummyKeyFile(), fileName: "bastion.pem", source: URL(fileURLWithPath: "/tmp/bastion.pem"))
        form.renameField(at: 0, to: "PEM")
        return form
    }

    // 상황: 사람이 새 PEM 항목을 등록하며 체크를 건드리지 않는다.
    // 기대: 조회만 켜진 채 저장된다(디폴트는 조회만).
    func test_새_PEM_항목은_조회만_켜진_채_저장된다() throws {
        XCTAssertEqual(try fileForm().build().delegation, SSHDelegation(read: true, writeUntil: nil))
    }

    // 상황: 사람이 지문을 확인하고 쓰기를 켠 뒤 저장한다. 나중에 수정 화면으로 다시 연다.
    // 기대: 켠 시각부터 30분이 저장되고, 수정 화면이 그 상태를 그대로 보인다. 끄면 지문 없이 꺼진다.
    func test_쓰기를_켜면_켠_시각부터_30분이_저장되고_수정_화면이_그대로_연다() throws {
        var form = try fileForm()
        form.setReadDelegated(false)
        form.grantWrite(at: now)
        let item = try form.build()
        XCTAssertEqual(item.delegation, SSHDelegation(read: false, writeUntil: now.addingTimeInterval(30 * 60)))
        XCTAssertEqual(item.delegation.writeMinutesLeft(at: now.addingTimeInterval(60)), 29)

        var reopened = RegisterForm.replacing(item)
        XCTAssertEqual(reopened.sshDelegation, item.delegation)
        reopened.revokeWrite()
        XCTAssertNil(try reopened.build().delegation.writeUntil)
    }

    // 상황: 파일 키가 없는 항목(웹 로그인 · API 토큰)을 저장한다.
    // 기대: SSH 위임을 저장하지 않는다. 뜻이 없는 위임이 남으면 nook list 가 그 항목에 위임 상태를 보인다.
    func test_파일_키가_없는_항목은_SSH_위임을_저장하지_않는다() throws {
        var form = RegisterForm.new
        form.name = "api"
        form.fields[0].name = "token"
        form.fields[0].value = fixtureValue(3)
        form.grantWrite(at: now)
        XCTAssertNil(try form.build().sshDelegation)
    }
}
