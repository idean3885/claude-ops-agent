import XCTest
@testable import NookCore

/// 에이전트 요청 처리의 보기 · 목록 · 항목 찾기 (docs/design/secrets.md 「흐름」 에이전트 요청, ADR-0053 「결정과 근거」 값을 돌려주는 요청을 두지 않는다, #1468).
/// connect 는 CredentialDeliveryTests 가 본다.
final class AgentServiceTests: XCTestCase {
    private let clock = TestClock()
    private var directory: URL!

    override func setUpWithError() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("nook-agent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        directory = URL(fileURLWithPath: realPath(base.path))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func item(name: String = "api", environment: String = "dev") -> ItemDraft {
        var draft = ItemDraft(item: VaultItem(environment: environment, name: name, destination: .none, fields: [], inputOrder: []))
        draft.addText("token", fixtureValue(1))
        draft.addText("아이디", "dummy-user", isSecret: false)
        return draft
    }

    private struct Fixture {
        let vault: FakeAgentVault
        let events: RecordedEvents
        let service: AgentService
    }

    private func makeService(_ items: [ItemDraft], open: Bool = true) -> Fixture {
        let vault = FakeAgentVault(contents: VaultContents(items: items.map(\.item), values: items.flatMap(\.values), pending: []),
                                   isOpen: open)
        let events = RecordedEvents()
        let service = AgentService(vault: vault, port: emptyPort(), events: events,
                                   originals: RemainingOriginals(url: directory.appendingPathComponent("remaining.json")),
                                   now: { [clock] in clock.now })
        return Fixture(vault: vault, events: events, service: service)
    }

    // 「환경/이름」이 맞으면 그 항목, 아니면 이름이 하나뿐일 때 그 항목이다. 이름이 여럿이면 고르지 않는다.
    func test_항목은_환경과_이름_또는_유일한_이름으로_찾는다() throws {
        let fixture = makeService([item(), item(name: "api", environment: "prod"), item(name: "db")])
        XCTAssertEqual(try fixture.service.show("prod/api").reference, "prod/api")
        XCTAssertEqual(try fixture.service.show("db").reference, "dev/db")
        XCTAssertThrowsError(try fixture.service.show("api")) { XCTAssertEqual(($0 as? AgentService.Denial)?.code, .ambiguousItem) }
        XCTAssertThrowsError(try fixture.service.show("없음")) { XCTAssertEqual(($0 as? AgentService.Denial)?.code, .unknownItem) }
    }

    // 상황: 에이전트가 nook secrets show 로 항목을 본다 (docs/design/secrets.md 「흐름」 에이전트 요청 첫 단계, #1485).
    // 기대: 승인(지문) 없이 필드 이름 · 용도 · 종류만 준다. 값이 실리면 대화에 남고, 지문을 물으면 보기마다 사람을 부른다.
    func test_항목_보기는_승인_없이_필드_이름과_용도만_준다() throws {
        let fixture = makeService([item()])
        let shown = try fixture.service.show("dev/api")
        XCTAssertEqual(shown.fields, [AgentShownItem.Field(name: "token", purpose: .password),
                                      AgentShownItem.Field(name: "아이디", purpose: .account)])
        XCTAssertEqual(shown.kind, CredentialKind.login.rawValue)
        XCTAssertNil(shown.adapter)
        XCTAssertEqual(fixture.vault.confirmReasons, [])
    }

    // 보기 · 목록의 응답과 거부 사유 어디에도 칸 값이 없어야 에이전트 대화에 값이 남지 않는다.
    func test_보기_목록_거부_사유에_값이_없다() throws {
        let fixture = makeService([item(), item(name: "api", environment: "prod")])
        var texts = [AgentShowing.render(try fixture.service.show("dev/api")), AgentListing.render(try fixture.service.list())]
        for reference in ["api", "없음"] {
            XCTAssertThrowsError(try fixture.service.show(reference)) { texts.append(($0 as? AgentService.Denial)?.message ?? "") }
        }
        texts += try fixture.events.listed.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        for text in texts {
            XCTAssertFalse(text.contains(fixtureValue(1)), text)
            XCTAssertFalse(text.contains("dummy-user"), text)
        }
    }

    // 상황: 사람이 항목을 지워 삭제 예정(10분)이 된 사이 AI 가 그 항목의 보기 · 목록을 요청한다.
    // 기대: 없는 항목으로 거부하고 목록에도 없다. 삭제 예정 항목이 쓰이면 사람이 지운 자격 증명이 10분 동안 계속 쓰인다.
    func test_삭제_예정_항목은_보기와_목록에서_없는_항목이다() throws {
        let fixture = makeService([item(), item(name: "db")])
        fixture.vault.contents.delete(id: fixture.vault.contents.visibleItems.first { $0.name == "api" }!.id, at: clock.now)
        XCTAssertThrowsError(try fixture.service.show("dev/api")) { XCTAssertEqual(($0 as? AgentService.Denial)?.code, .unknownItem) }
        XCTAssertEqual(try fixture.service.list().map(\.reference), ["dev/db"])
    }
}

/// 실제 지문 잠금(가짜 보안 칩)으로 여는 금고. 잠겨 있을 때 지문 한 번 · 이유 문구가 보안 칩까지 가는지 본다.
final class LockedVaultAgentTests: XCTestCase {
    private let clock = TestClock()

    // 금고가 잠겨 있으면 보안 칩 키를 한 번만 쓰고, 지문 대화상자의 이유 문구가 에이전트 요청을 보인다. 연 뒤에는 다시 묻지 않는다.
    func test_잠긴_금고의_에이전트_요청은_보안_칩_지문을_한_번_묻는다() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-agent-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let enclave = FakeEnclave()
        let lock = VaultLock(store: enclave, now: { [clock] in clock.now })
        let vault = VaultFile(url: directory.appendingPathComponent("vault.nook"), keySource: lock)
        try lock.create(vault, try lock.prepareNewVault())
        for name in ["api", "db"] {
            var draft = ItemDraft(item: VaultItem(environment: "dev", name: name, destination: .none, fields: [], inputOrder: []))
            draft.addText("token", fixtureValue(1))
            try vault.update { try $0.save(draft) }
        }
        lock.lock()

        let service = AgentService(vault: LockedVault(vault: vault, lock: lock), port: emptyPort(), events: RecordedEvents(),
                                   originals: RemainingOriginals(url: directory.appendingPathComponent("remaining.json")),
                                   now: { [clock] in clock.now })
        XCTAssertEqual(try service.show("dev/api").reference, "dev/api")
        XCTAssertEqual(enclave.uses, 1)
        XCTAssertEqual(enclave.reasons.count, 1)
        XCTAssertTrue(enclave.reasons[0]?.contains("dev/api") == true)
        if case .unlocked = lock.state {} else { XCTFail("금고가 열려야 한다") }

        XCTAssertEqual(try service.show("dev/db").reference, "dev/db")
        XCTAssertEqual(enclave.uses, 1)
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

    func saveAuthScheme(_ scheme: AuthScheme, itemID: UUID, reason: String) throws {
        confirmReasons.append(reason)
        if let confirmFailure { throw confirmFailure }
        guard var item = contents.item(id: itemID) else { throw VaultContents.ValueRejection.unknownItem }
        item.authScheme = scheme
        try contents.save(item)
    }
}

/// 어댑터가 없는 포트. show · list 만 보는 테스트가 쓴다. connect 는 모두 거부한다.
func emptyPort() -> CredentialDeliveryPort {
    AdapterPort(adapters: [], verifier: FakeVerifier())
}

/// 실행 파일 확인의 가짜. 해시는 경로마다 정해 두고, Apple 서명은 appleSigned 에 든 경로만이다.
final class FakeVerifier: ExecutableVerifying {
    var digests: [String: String] = [:]
    var appleSigned: Set<String> = [SSHAdapter.defaultExecutable, APIAdapter.defaultExecutable]

    func sha256(ofFileAt path: String) throws -> String {
        guard let digest = digests[path] else { throw CocoaError(.fileReadNoSuchFile) }
        return digest
    }

    func isAppleSigned(_ path: String) -> Bool { appleSigned.contains(path) }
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
    /// 사전 조건 실패 알림: 실행 기록과 사유.
    private(set) var preconditions: [(entry: UsageEntry, reason: String)] = []
    func preconditionFailed(_ entry: UsageEntry, reason: String) { preconditions.append((entry, reason)) }
}
