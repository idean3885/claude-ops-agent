import CryptoKit
import XCTest
@testable import NookCore

/// 키체인 이관 (docs/design/secrets.md 「흐름」 이관, #1469). 키체인 대신 메모리 안 원천으로 묶기 · 건너뛰기 · 개수 대조를 본다.
final class KeychainImportTests: XCTestCase {
    private var directory: URL!
    private var url: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-import-\(UUID().uuidString)")
        url = directory.appendingPathComponent("Nook/vault.nook")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private let service = "example.scripts"

    // MARK: 키 이름 묶기

    // 스크립트 자격은 「항목/칸」 꼴로 흩어져 있다. 같은 앞부분의 키가 한 항목의 칸이 되어야 키 · 시크릿을 함께 쓴다.
    func test_스크립트용_키를_마지막_슬래시로_나눠_한_항목의_칸으로_묶는다() {
        let plan = KeychainImport.plan(service: service, accounts: ["example/dev/api-secret", "example/dev/api-key", "other/token"])
        XCTAssertEqual(plan.items.map(\.path), ["example/dev", "other"])
        XCTAssertEqual(plan.items[0].fieldNames, ["api-key", "api-secret"])
        XCTAssertEqual(plan.items[0].destination, .none)
        XCTAssertEqual(plan.items[1].fieldNames, ["token"])
        XCTAssertEqual(plan.keyCount, 3)
    }

    // 슬래시 없는 토큰 하나짜리 키도 옮겨야 원래 키를 지울 수 있다. 칸 이름은 「값」이다.
    func test_슬래시가_없는_키는_키_이름이_항목이고_칸은_값이다() {
        let plan = KeychainImport.plan(service: service, accounts: ["deploy-token"])
        XCTAssertEqual(plan.items.map(\.name), ["deploy-token"])
        XCTAssertEqual(plan.items[0].fieldNames, [KeychainImport.singleFieldName])
        XCTAssertEqual(plan.items[0].environment, "")
    }

    // 항목 경로에 / 가 있으면 첫 조각이 환경 기본값이고 이름에서 뗀다. 「환경/이름」이 원래 키의 앞부분과 같아야
    // 에이전트가 원래 쓰던 경로로 항목을 가리킨다. 조각 둘인 키는 첫 조각이 곧 항목이라 떼지 않는다.
    func test_항목_경로의_첫_조각은_환경_기본값이고_이름에서_뗀다() {
        let plan = KeychainImport.plan(service: service, accounts: ["example/dev/api-key", "team/api-key"])
        XCTAssertEqual(plan.items.map(\.environment), ["example", ""])
        XCTAssertEqual(plan.items.map(\.name), ["dev", "team"])
        XCTAssertEqual(plan.items.map(\.reference), ["example/dev", "team"])
    }

    // 화면에서 환경을 바꿔도 이름은 그대로다. 환경과 이름은 따로 정한다.
    func test_화면에서_환경을_바꿔도_이름은_그대로다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        source.put(service: service, account: "example/dev/api-key", data: Data(fixtureValue(110).utf8))
        var preview = try KeychainImport.plan(.service(service), source: source)
        preview.items[0].environment = "prod"
        _ = try KeychainImport.run(preview, source: source, vault: vault)
        let item = try XCTUnwrap(try vault.load().items.first)
        XCTAssertEqual(item.environment, "prod")
        XCTAssertEqual(item.name, "dev")
    }

    // 조각이 빈 이름은 항목 · 칸으로 나눌 수 없다. 버리지 않고 원래 키 수에 넣어야, 지우라는 안내가 그 키를 잃게 하지 않는다.
    func test_조각이_빈_키_이름은_묶지_않고_원래_키_수에_든다() {
        let odd = ["", "/lead", "trail/", "a//b", " /x"]
        let plan = KeychainImport.plan(service: service, accounts: odd + ["ok/field"])
        XCTAssertEqual(plan.items.map(\.name), ["ok"])
        XCTAssertEqual(Set(plan.unusableKeys.map(\.account)), Set(odd))
        XCTAssertTrue(plan.unusableKeys.allSatisfy { $0.reason == .unsplittableName })
        XCTAssertEqual(plan.keyCount, 6)
    }

    // 이전 암호 앱 서비스를 원천 1 로 읽으면 JSON 덩어리가 한 칸이 된다. 원천 2 로 보낸다.
    func test_이전_암호_앱_서비스는_키체인_서비스로_읽지_않는다() {
        let source = MemoryKeychain()
        for name in [KeychainImport.previousAppService, KeychainImport.previousAppPendingService, " "] {
            XCTAssertThrowsError(try KeychainImport.plan(.service(name), source: source), name)
        }
    }

    // MARK: 옛 항목 → 웹 항목

    // 옛 앱 항목은 호스트마다 아이디 · 암호다. 단축키 입력이 이어지게 웹 목적지 · 기본 칸 · 기본 순서로 옮긴다.
    func test_이전_암호_앱_항목은_호스트_웹_항목의_아이디_암호로_옮긴다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        try source.putCredential(host: "login.dev.example.com", username: "dummy-user", password: fixtureValue(90))
        let result = try KeychainImport.run(try KeychainImport.plan(.previousApp, source: source), source: source, vault: vault)

        let contents = try vault.load()
        let item = try XCTUnwrap(contents.items.first)
        XCTAssertEqual(item.name, "login.dev.example.com")
        XCTAssertEqual(item.environment, "")
        XCTAssertEqual(item.destination, .web(host: try HostName(normalizing: "login.dev.example.com")))
        XCTAssertEqual(item.fields.map(\.name), ["아이디", "암호"])
        XCTAssertEqual(item.fields.map(\.purpose), [.account, .password])
        let resolved = try contents.resolvedFields(of: item)
        XCTAssertEqual(resolved.map(\.value), ["dummy-user", fixtureValue(90)])
        XCTAssertEqual(resolved.map(\.isSecret), [false, true])
        XCTAssertEqual(item.inputOrder, WebDefaults.inputOrder)
        XCTAssertEqual(result.movedKeys, 1)
        XCTAssertEqual(result.movedFields, 2)
    }

    // 회전 보류는 확정 전 값이라 옮기면 어느 값이 맞는지 흐려진다. 옮기지 않고 호스트만 안내한다.
    func test_회전_보류는_옮기지_않고_호스트만_안내한다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        try source.putCredential(host: "login.dev.example.com", username: "u", password: fixtureValue(91))
        source.put(service: KeychainImport.previousAppPendingService, account: "login.dev.example.com", data: Data(fixtureValue(92).utf8))
        let plan = try KeychainImport.plan(.previousApp, source: source)
        XCTAssertEqual(plan.pendingAccounts, ["login.dev.example.com"])

        let result = try KeychainImport.run(plan, source: source, vault: vault)
        XCTAssertEqual(result.pendingAccounts, ["login.dev.example.com"])
        XCTAssertFalse(source.reads.contains { $0.service == KeychainImport.previousAppPendingService })
        let contents = try vault.load()
        XCTAssertEqual(contents.text(contents.items.first, "암호"), fixtureValue(91))
    }

    // 옛 앱의 접근 목록 되돌리기가 중간에 멈추면 `<호스트>.repair` 가 남는다. 호스트 항목으로 옮기면 가짜 항목이 생기므로
    // 옮기지 않고 안내만 하고, 같은 서비스를 지우는 대조에는 건너뜀으로 센다.
    func test_중단된_되돌리기_흔적은_옮기지_않고_건너뜀으로_센다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        try source.putCredential(host: "login.dev.example.com", username: "u", password: fixtureValue(113))
        source.put(service: KeychainImport.previousAppService, account: "login.dev.example.com.repair", data: Data())
        let plan = try KeychainImport.plan(.previousApp, source: source)
        XCTAssertEqual(plan.items.map(\.name), ["login.dev.example.com"])
        XCTAssertEqual(plan.repairAccounts, ["login.dev.example.com.repair"])

        let result = try KeychainImport.run(plan, source: source, vault: vault)
        XCTAssertEqual(result.originalKeys, 2)
        XCTAssertEqual(result.skippedKeys, 1)
        XCTAssertEqual(result.repairAccounts, ["login.dev.example.com.repair"])
        XCTAssertFalse(source.reads.contains { $0.account.hasSuffix(".repair") })
        XCTAssertTrue(result.allowsDeletingSource)
        XCTAssertEqual(try vault.load().items.count, 1)
    }

    // 되돌리기가 원래 키를 지운 뒤 멈추면 값은 흔적에만 있다. 원래 키가 함께 있을 때만 건너뛰고,
    // 혼자 남은 흔적은 실패로 세어 서비스를 지우라는 안내로 그 값을 잃지 않게 한다. 값은 어느 쪽이든 읽지 않는다.
    func test_원래_키_없이_혼자_남은_되돌리기_흔적은_실패로_세어_삭제를_안내하지_않는다() throws {
        let source = MemoryKeychain()
        try source.putCredential(host: "login.dev.example.com", username: "u", password: fixtureValue(114))
        source.put(service: KeychainImport.previousAppService, account: "login.dev.example.com.repair", data: Data())
        let paired = try KeychainImport.run(try KeychainImport.plan(.previousApp, source: source), source: source,
                                            vault: try setUpVault(at: url))
        XCTAssertEqual(paired.repairAccounts, ["login.dev.example.com.repair"])
        XCTAssertTrue(paired.allowsDeletingSource)

        source.remove(service: KeychainImport.previousAppService, account: "login.dev.example.com")
        let alone = try KeychainImport.run(try KeychainImport.plan(.previousApp, source: source), source: source,
                                           vault: try setUpVault(at: directory.appendingPathComponent("other/vault.nook")))
        XCTAssertEqual(alone.failures, [KeyFailure(account: "login.dev.example.com.repair", reason: .orphanRepair)])
        XCTAssertEqual(alone.repairAccounts, [])
        XCTAssertFalse(alone.allowsDeletingSource)
        XCTAssertFalse(source.reads.contains { $0.account.hasSuffix(".repair") })
    }

    // 호스트 규칙을 벗어난 옛 키는 웹 항목으로 만들 수 없다. 실패로 남겨 원래 항목 삭제를 안내하지 않는다.
    func test_호스트가_아닌_옛_키는_실패로_남는다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        source.put(service: KeychainImport.previousAppService, account: "not a host", data: Data())
        let result = try KeychainImport.run(try KeychainImport.plan(.previousApp, source: source), source: source, vault: vault)
        XCTAssertEqual(result.failures, [KeyFailure(account: "not a host", reason: .invalidHost)])
        XCTAssertFalse(result.allowsDeletingSource)
    }

    // MARK: 값은 옮기기 뒤에만

    // 옮기기 전 화면에 값이 나오거나 대화상자가 뜨면 안 된다. 미리보기는 값을 읽지 않고, 모델 어디에도 값이 없다.
    func test_미리보기는_값을_읽지_않고_모델에_값이_없다() throws {
        let source = MemoryKeychain()
        source.put(service: service, account: "example/dev/api-key", data: Data(fixtureValue(93).utf8))
        try source.putCredential(host: "login.dev.example.com", username: "dummy-user", password: fixtureValue(94))

        let plans = [try KeychainImport.plan(.service(service), source: source), try KeychainImport.plan(.previousApp, source: source)]
        XCTAssertEqual(source.reads.count, 0)
        for plan in plans {
            let dump = String(reflecting: plan) + "\(plan)"
            for secret in [fixtureValue(93), fixtureValue(94), "dummy-user"] { XCTAssertFalse(dump.contains(secret), secret) }
        }
    }

    // MARK: 건너뛰기 · 계속하기

    // 다시 실행해도 안전해야 한다. 같은 이름의 항목은 덮어쓰지 않고, 그 항목의 값은 읽지도 않는다(대화상자를 줄인다).
    func test_같은_이름의_항목이_금고에_있으면_덮어쓰지_않고_값도_읽지_않는다() throws {
        let vault = try setUpVault(at: url)
        var draft = ItemDraft(item: VaultItem(environment: "example", name: "dev", destination: .none, fields: [], inputOrder: []))
        draft.addText("api-key", fixtureValue(95))
        let existing = draft.item
        try vault.update { try $0.save(draft) }
        let source = MemoryKeychain()
        source.put(service: service, account: "example/dev/api-key", data: Data(fixtureValue(96).utf8))
        source.put(service: service, account: "other/token", data: Data(fixtureValue(97).utf8))

        let result = try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault)
        XCTAssertEqual(result.skippedItems, ["example/dev"])  // 「환경/이름」
        XCTAssertEqual(result.skippedKeys, 1)
        XCTAssertEqual(result.movedKeys, 1)
        XCTAssertEqual(source.reads.map(\.account), ["other/token"])
        let contents = try vault.load()
        XCTAssertEqual(contents.item(id: existing.id), existing)
        XCTAssertEqual(contents.items.count, 2)

        let again = try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault)
        XCTAssertEqual(again.skippedKeys, 2)
        XCTAssertEqual(again.movedKeys, 0)
        XCTAssertEqual(try vault.load().items.count, 2)
    }

    // 같은 이름이라도 환경이 다르면 다른 항목이다(dev 와 prod 의 같은 이름). 건너뛰지 않고 따로 들어가야 한다.
    func test_같은_이름이라도_환경이_다르면_따로_옮긴다() throws {
        let vault = try setUpVault(at: url)
        var existing = ItemDraft(item: VaultItem(environment: "prod", name: "dev", destination: .none, fields: [], inputOrder: []))
        existing.addText("api-key", fixtureValue(111))
        try vault.update { try $0.save(existing) }
        let source = MemoryKeychain()
        source.put(service: service, account: "example/dev/api-key", data: Data(fixtureValue(112).utf8))

        let result = try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault)
        XCTAssertEqual(result.movedItems, ["example/dev"])
        XCTAssertEqual(result.skippedItems, [])
        XCTAssertEqual(Set(try vault.load().items.map(\.reference)), ["prod/dev", "example/dev"])
    }

    // 대화상자에서 거부한 키가 있어도 나머지는 옮긴다. 거부한 키의 항목은 칸이 빠진 채 들어가지 않게 항목째 남긴다.
    func test_거부한_키의_항목만_남기고_나머지는_옮긴다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        source.put(service: service, account: "example/dev/api-key", data: Data(fixtureValue(98).utf8))
        source.put(service: service, account: "example/dev/api-secret", data: Data(fixtureValue(99).utf8))
        source.put(service: service, account: "other/token", data: Data(fixtureValue(100).utf8))
        source.refuse["example/dev/api-secret"] = -128

        let result = try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault)
        XCTAssertEqual(result.failures, [KeyFailure(account: "example/dev/api-secret", reason: .denied),
                                         KeyFailure(account: "example/dev/api-key", reason: .otherKeyFailed)])
        XCTAssertEqual(result.movedItems, ["other"])
        XCTAssertEqual(try vault.load().items.map(\.name), ["other"])
    }

    // 옮긴 칸은 모두 비밀 칸이고, 환경 변수 이름은 칸 이름의 기본 이름을 쓴다(#1468).
    func test_키체인_서비스에서_옮긴_칸은_비밀_칸이고_환경_변수_이름은_기본_이름이다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        source.put(service: service, account: "example/dev/api-key", data: Data(fixtureValue(101).utf8))
        source.put(service: service, account: "example/dev/api-secret", data: Data(fixtureValue(102).utf8))
        _ = try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault)

        let contents = try vault.load()
        let item = try XCTUnwrap(contents.items.first)
        XCTAssertEqual(item.environment, "example")
        XCTAssertEqual(item.name, "dev")
        let resolved = try contents.resolvedFields(of: item)
        XCTAssertEqual(resolved.map(\.value), [fixtureValue(101), fixtureValue(102)])
        XCTAssertTrue(resolved.allSatisfy(\.isSecret))
        XCTAssertEqual(item.fields.map(\.effectiveEnvironmentName), ["API_KEY", "API_SECRET"])
    }

    // 화면에서 고친 환경이 저장된 항목에 들어가야 한다. 미리보기 뒤 새로 생긴 키도 세어 원래 키 수가 지금 키체인과 맞는다.
    func test_고친_환경으로_옮기고_미리보기_뒤_생긴_키도_센다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        source.put(service: service, account: "example/dev/api-key", data: Data(fixtureValue(103).utf8))
        var preview = try KeychainImport.plan(.service(service), source: source)
        preview.items[0].environment = "dev"
        source.put(service: service, account: "late/token", data: Data(fixtureValue(104).utf8))

        let result = try KeychainImport.run(preview, source: source, vault: vault)
        XCTAssertEqual(result.originalKeys, 2)
        XCTAssertEqual(result.movedKeys, 2)
        XCTAssertEqual(Set(try vault.load().items.map(\.reference)), ["dev/dev", "late"])
    }

    // MARK: 개수 대조 · 삭제 안내

    // 원래 수 == 옮긴 수 + 이미 있어 건너뛴 수 이고 실패가 없을 때만 원래 항목을 지워도 된다고 안내한다. 하나라도 실패면 지우면 잃는다.
    func test_실패가_하나라도_있으면_원래_항목_삭제를_안내하지_않는다() {
        var result = ImportResult(service: service)
        result.originalKeys = 3
        result.movedKeys = 2
        result.skippedKeys = 1
        XCTAssertTrue(result.allowsDeletingSource)

        result.failures = [KeyFailure(account: "x/y", reason: .denied)]
        XCTAssertFalse(result.allowsDeletingSource)

        result.failures = []
        result.skippedKeys = 0
        XCTAssertFalse(result.allowsDeletingSource)
    }

    func test_모두_옮기면_지울_서비스_이름과_함께_삭제를_안내한다() throws {
        let vault = try setUpVault(at: url)
        let source = MemoryKeychain()
        source.put(service: service, account: "example/dev/api-key", data: Data(fixtureValue(105).utf8))
        source.put(service: service, account: "bad/", data: Data(fixtureValue(106).utf8))
        let partial = try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault)
        XCTAssertEqual(partial.originalKeys, 2)
        XCTAssertFalse(partial.allowsDeletingSource)

        source.remove(service: service, account: "bad/")
        let complete = try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault)
        XCTAssertTrue(complete.allowsDeletingSource)
        XCTAssertEqual(complete.service, service)
    }

    // MARK: 한 번 저장

    // 한 번의 이관은 금고를 한 번 열어 한 번 쓴다. 항목마다 쓰면 지문 · 백업이 항목 수만큼 돌고 중간에 멈추면 반만 옮겨진다.
    func test_여러_항목을_옮겨도_금고는_한_번_열고_한_번_쓴다() throws {
        let keys = CountingKeySource()
        let vault = VaultFile(url: url, keySource: keys)
        try vault.create(header: VaultHeader(), key: keys.key)
        let source = MemoryKeychain()
        for name in ["a/k", "b/k", "c/k"] { source.put(service: service, account: name, data: Data(fixtureValue(107).utf8)) }
        let before = try Data(contentsOf: url)

        let result = try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault)
        XCTAssertEqual(result.movedItems.count, 3)
        XCTAssertEqual(keys.uses, 1)
        XCTAssertNotEqual(try Data(contentsOf: url), before)
    }

    // 금고를 열지 못하면(지문 취소) 값을 하나도 읽지 않고 아무것도 쓰지 않는다.
    func test_금고를_열지_못하면_값을_읽지_않는다() throws {
        let keys = CountingKeySource()
        let vault = VaultFile(url: url, keySource: keys)
        try vault.create(header: VaultHeader(), key: keys.key)
        keys.failure = EnclaveFailure.cancelled
        let source = MemoryKeychain()
        source.put(service: service, account: "a/k", data: Data(fixtureValue(108).utf8))

        XCTAssertThrowsError(try KeychainImport.run(try KeychainImport.plan(.service(service), source: source), source: source, vault: vault))
        XCTAssertEqual(source.reads.count, 0)
    }
}

/// 메모리 안 키체인. 값 읽기를 기록하고, 정한 키는 상태 번호로 거부한다.
final class MemoryKeychain: KeychainItemSource {
    private var store: [String: [String: Data]] = [:]
    private(set) var reads: [(service: String, account: String)] = []
    var refuse: [String: Int32] = [:]

    func put(service: String, account: String, data: Data) { store[service, default: [:]][account] = data }

    func remove(service: String, account: String) { store[service]?[account] = nil }

    func putCredential(host: String, username: String, password: String) throws {
        let entry = CredentialEntry(host: try HostName(normalizing: host), username: username, password: password)
        put(service: KeychainImport.previousAppService, account: entry.host.value, data: try entry.payloadJSON())
    }

    func accountNames(service: String) throws -> [String] { (store[service] ?? [:]).keys.sorted() }

    func secretData(service: String, account: String) throws -> Data {
        reads.append((service, account))
        if let status = refuse[account] { throw KeychainReadFailure(status: status) }
        guard let data = store[service]?[account] else { throw KeychainReadFailure(status: -25300) }
        return data
    }
}

/// 마스터 키를 꺼낸 횟수를 센다. 금고 한 번 열기 = 한 번이다.
final class CountingKeySource: MasterKeySource {
    let key = SymmetricKey(size: .bits256)
    private(set) var uses = 0
    var failure: Error?

    func masterKey(for header: VaultHeader) throws -> SymmetricKey {
        uses += 1
        if let failure { throw failure }
        return key
    }
}
