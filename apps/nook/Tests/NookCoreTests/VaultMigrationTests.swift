import CryptoKit
import XCTest
@testable import NookCore

/// 스키마 버전 3 에서 지금 버전으로의 마이그레이션 (docs/design/migrations/vault-v4.md, #1571). 버전 4 에서 오는 것은 VaultV4MigrationTests 가 본다.
final class VaultMigrationTests: XCTestCase {
    /// 0.37.0 의 코드가 저장한 스키마 버전 3 본문(더미 값). 고치지 않는다: 지금 코드로 다시 만들면 실제 이전 금고와 달라져도 드러나지 않는다.
    private static let v3 = #"""
        {"formatVersion":3,"items":[{"delegations":{},"destination":{"web":{"host":"login.dev.example.com"}},"environment":"dev","fields":[{"name":"아이디","purpose":"account","valueID":"00000000-0000-0000-0000-000000000011"},{"name":"암호","purpose":"password","valueID":"00000000-0000-0000-0000-000000000012"}],"id":"00000000-0000-0000-0000-000000000001","inPasswordsApp":true,"inputOrder":[{"field":{"name":"아이디"}},{"tab":{}},{"field":{"name":"암호"}},{"enter":{}}],"memo":"메모","name":"콘솔"},{"authScheme":{"baseURL":"https://api.example.com","placements":[{"location":"header","name":"X-Token","purpose":"secret"}]},"delegations":{"api":{"read":false,"writeUntil":800000000}},"destination":{"none":{}},"environment":"","fields":[{"name":"토큰","purpose":"secret","valueID":"00000000-0000-0000-0000-000000000021"}],"id":"00000000-0000-0000-0000-000000000002","inPasswordsApp":false,"inputOrder":[{"field":{"name":"토큰"}}],"name":"api","tunnel":{"remoteHost":"10.0.0.5","remotePort":8080,"viaItemID":"00000000-0000-0000-0000-000000000003"}},{"adapter":"deploy-tool","delegations":{},"destination":{"tool":{"bundleID":"com.example.tool","displayName":"도구"}},"environment":"","fields":[{"name":"PEM","purpose":"fileKey","valueID":"00000000-0000-0000-0000-000000000031"}],"id":"00000000-0000-0000-0000-000000000003","inPasswordsApp":false,"inputOrder":[],"name":"bastion"},{"delegations":{},"deletedAt":800000100,"destination":{"none":{}},"environment":"","fields":[{"name":"값","purpose":"general","valueID":"00000000-0000-0000-0000-000000000041"}],"id":"00000000-0000-0000-0000-000000000004","inPasswordsApp":false,"inputOrder":[],"name":"지운 항목"}],"pending":[{"value":"v3-new-password","valueID":"00000000-0000-0000-0000-000000000012"},{"value":"v3-new-token","valueID":"00000000-0000-0000-0000-000000000021"}],"registeredPrograms":[{"actions":[{"access":"read","name":"status"}],"displayName":"배포 도구","kind":"deploy-tool","pin":{"sha256":{"digest":"abc","path":"/usr/local/bin/deploy"}}}],"values":[{"id":"00000000-0000-0000-0000-000000000011","isSecret":false,"kind":"text","name":"아이디","value":"dummy-user"},{"id":"00000000-0000-0000-0000-000000000012","isSecret":true,"kind":"text","name":"암호","value":"v3-old-password"},{"id":"00000000-0000-0000-0000-000000000021","isSecret":true,"kind":"text","name":"토큰","value":"v3-old-token"},{"fileName":"bastion.pem","id":"00000000-0000-0000-0000-000000000031","isSecret":true,"kind":"file","name":"PEM","value":"ZHVtbXkgcGVt"},{"id":"00000000-0000-0000-0000-000000000041","isSecret":false,"kind":"text","name":"값","value":"v3-gone"}]}
        """#

    private let web = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    private let api = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
    private let ssh = UUID(uuidString: "00000000-0000-0000-0000-000000000003")!
    private let gone = UUID(uuidString: "00000000-0000-0000-0000-000000000004")!
    private let keys = FixedKeySource()
    private var directory: URL!
    private var url: URL { directory.appendingPathComponent("vault.nook") }
    private var copy: URL { directory.appendingPathComponent("vault.v3.nook") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nook-migration-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try FileManager.default.removeItem(at: directory)
    }

    private func sealed(_ body: String = v3) throws -> Data {
        let header = VaultHeader().encoded()
        return header + (try AES.GCM.seal(Data(body.utf8), using: keys.key, authenticating: header).combined!)
    }

    private func oldVault() throws -> VaultFile {
        try sealed().write(to: url)
        return VaultFile(url: url, keySource: keys)
    }

    private func names() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: directory.path)) }

    // 상황: 버전 3 금고를 쓰던 사람이 업데이트한 뒤 금고를 연다.
    // 기대: 항목 · 값 · 위임 · 인증 방식 · 터널 · 등록한 프로그램이 모두 그대로다. 10분이 지난 삭제 예정 항목만 없다. 하나라도 빠지면 로그인이나 AI 위임을 잃는다.
    func test_버전_3_금고를_열면_모든_내용이_그대로다() throws {
        let contents = try oldVault().load()
        XCTAssertEqual(contents.formatVersion, VaultContents.currentFormatVersion)
        XCTAssertEqual(contents.categories, [])
        let web = try XCTUnwrap(contents.item(id: self.web)), api = try XCTUnwrap(contents.item(id: self.api)), ssh = try XCTUnwrap(contents.item(id: self.ssh))
        XCTAssertEqual(web.reference, "dev/콘솔")
        XCTAssertEqual(web.destination.label, "login.dev.example.com")
        XCTAssertEqual(web.memo, "메모")
        XCTAssertTrue(web.inPasswordsApp)
        XCTAssertEqual(try contents.typingSteps(for: web), [.text("dummy-user"), .tab, .text("v3-old-password"), .enter])
        XCTAssertEqual(api.delegation(for: .api), Delegation(read: false, writeUntil: Date(timeIntervalSinceReferenceDate: 800_000_000)))
        XCTAssertEqual(api.authScheme, AuthScheme(baseURL: "https://api.example.com", placements: [.init(purpose: .secret, location: .header, name: "X-Token")]))
        XCTAssertEqual(api.tunnel, .init(viaItemID: self.ssh, remoteHost: "10.0.0.5", remotePort: 8080))
        XCTAssertEqual(ssh.adapter, AdapterKind(rawValue: "deploy-tool"))
        XCTAssertEqual(try contents.resolvedFields(of: ssh)[0].fileContents, Data("dummy pem".utf8))
        XCTAssertEqual(try contents.resolvedFields(of: ssh)[0].fileName, "bastion.pem")
        XCTAssertNil(contents.item(id: gone))
        XCTAssertEqual(contents.values.count, Set(contents.items.flatMap { $0.fields.map(\.valueID) }).count, "지운 항목의 값이 남았다")
        XCTAssertEqual(contents.registeredPrograms, [AdapterRegistration(id: AdapterKind(rawValue: "deploy-tool"), displayName: "배포 도구",
                                                                        pin: .sha256(path: "/usr/local/bin/deploy", digest: "abc"),
                                                                        actions: [RegisteredAction(name: "status", access: .read)])])
    }

    // 상황: 이전 버전의 회전이 저장하지 않고 남긴 새 값이 금고에 있다. 목적지에서는 이미 그 값으로 바꿨을 수 있다.
    // 기대: 그 항목의 새 필드에서 찾을 수 있고, 화면에서는 가려지며, 「입력」 · API 요청 · 항목 저장은 전과 같다.
    func test_회전_보류는_가려진_새_필드로_남고_입력과_요청을_바꾸지_않는다() throws {
        var contents = try oldVault().load()
        for (id, field, value) in [(web, "암호 (보류된 새 값)", "v3-new-password"), (api, "토큰 (보류된 새 값)", "v3-new-token")] {
            let item = try XCTUnwrap(contents.item(id: id))
            XCTAssertEqual(contents.text(item, field), value)
            XCTAssertEqual(item.field(named: field)?.purpose.hidesValue, true)
            XCTAssertFalse(item.inputOrder.contains(.field(name: field)))
            XCTAssertNoThrow(try contents.save(item))
        }
        XCTAssertEqual(contents.item(id: web)?.credentialKind, .login)
        XCTAssertEqual(contents.item(id: api)?.credentialKind, .api)
        XCTAssertEqual(contents.item(id: api)?.fields.filter { $0.purpose == .secret }.count, 1)
    }

    // 상황: 보류된 값이 저장된 값과 같거나, 그 값을 쓰는 항목이 여럿이다. 기대: 같으면 필드를 만들지 않는다. 여럿이면 첫 항목에만 둔다.
    func test_보류는_필요할_때만_한_항목에_둔다() throws {
        let same = Self.v3.replacingOccurrences(of: #""value":"v3-new-password""#, with: #""value":"v3-old-password""#)
        try sealed(same).write(to: url)
        XCTAssertEqual(try VaultFile(url: url, keySource: keys).load().item(id: web)?.fields.count, 2)

        let password = UUID(uuidString: "00000000-0000-0000-0000-000000000012")!
        func item(_ name: String) -> VaultItem {
            VaultItem(environment: "", name: name, destination: .none,
                                 fields: [.init(name: "암호", purpose: .password, valueID: password)], inputOrder: [])
        }
        var contents = VaultContents(items: [item("첫 항목"), item("다음 항목")],
                                     values: [VaultValue(id: password, name: "암호", kind: .text, content: "v3-old-password", isSecret: true)])
        contents.keepPending("v3-new-password", of: password)
        XCTAssertEqual(contents.items.map(\.fields.count), [2, 1])
    }

    // 상황: 업데이트한 뒤 저장하지 않고 금고를 여러 번 연다. 화면을 열 때와 저장할 때 각각 변환한다.
    // 기대: 변환 결과가 매번 같고 파일은 그대로다. id 가 달라지면 저장이 「값 없음」으로 거부된다.
    func test_저장하기_전에는_열_때마다_같은_결과이고_파일은_그대로다() throws {
        let vault = try oldVault()
        let before = try Data(contentsOf: url)
        XCTAssertEqual(try vault.load(), try vault.load())
        XCTAssertEqual(try Data(contentsOf: url), before)
        XCTAssertEqual(try names(), ["vault.nook"])
    }

    // 상황: 업데이트한 뒤 처음 저장한다. 자동 백업은 같은 이름으로 덮어써 이전 스키마가 남지 않는다.
    // 기대: 저장 직전의 파일이 사본으로 남고 금고는 지금 버전이다. 다음 저장은 사본을 바꾸지 않는다.
    func test_처음_저장할_때만_이전_금고를_사본으로_남긴다() throws {
        let vault = try oldVault()
        let before = try Data(contentsOf: url)
        try vault.update { _ = try $0.createCategory("업무") }
        XCTAssertEqual(try Data(contentsOf: copy), before)
        XCTAssertEqual(try VaultFile.openVersioned(try Data(contentsOf: url), key: keys.key).version, VaultContents.currentFormatVersion)
        XCTAssertEqual(try VaultFile.openVersioned(try Data(contentsOf: copy), key: keys.key).version, 3)
        XCTAssertEqual(try vault.load().categories.map(\.name), ["업무"])
        XCTAssertEqual(try vault.load().item(id: web)?.fields.count, 3)
        try vault.update { _ = try $0.createCategory("개인") }
        XCTAssertEqual(try Data(contentsOf: copy), before)
    }

    // 상황: 디스크에 쓸 수 없어 사본을 만들지 못한다. 기대: 저장이 실패하고 금고 파일이 바뀌지 않는다.
    func test_사본을_만들지_못하면_금고를_저장하지_않는다() throws {
        let vault = try oldVault()
        let before = try Data(contentsOf: url)
        // 사본 자리를 지울 수 없는 폴더로 막는다. 금고 파일 자리는 쓸 수 있다.
        try FileManager.default.createDirectory(at: copy.appendingPathComponent("x"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try vault.update { _ = try $0.createCategory("업무") }) { XCTAssertEqual($0 as? VaultFile.Failure, .migrationCopyFailed) }
        XCTAssertEqual(try Data(contentsOf: url), before)
    }

    // 상황: 버전 3 때의 백업으로 복구한다. 복구한 뒤의 자동 백업은 그 백업을 지금 버전으로 덮어쓴다.
    // 기대: 지금 버전의 금고가 되고 값이 그대로이며, 복구에 쓴 원본이 사본으로 남는다.
    func test_버전_3_백업으로_복구한다() throws {
        let vault = VaultFile(url: url, keySource: keys)
        let source = try sealed()
        try vault.rewrite(from: source, header: VaultHeader(), key: keys.key)
        XCTAssertEqual(try Data(contentsOf: copy), source)
        XCTAssertEqual(try VaultFile.openVersioned(try Data(contentsOf: url), key: keys.key).version, VaultContents.currentFormatVersion)
        let contents = try vault.load()
        XCTAssertEqual(contents.text(contents.item(id: web), "암호"), "v3-old-password")
    }

    // 상황: 더 새로운 앱이 저장한 버전 6 금고를 이 앱으로 연다. 기대: 열지도 저장하지도 않는다. 모르는 내용을 버린 채 덮어쓰면 잃는다.
    func test_더_높은_버전의_금고는_열지도_바꾸지도_않는다() throws {
        let body = Self.v3.replacingOccurrences(of: #""formatVersion":3"#, with: #""formatVersion":6"#)
        let file = try sealed(body)
        try file.write(to: url)
        let vault = VaultFile(url: url, keySource: keys)
        XCTAssertThrowsError(try vault.load()) { XCTAssertEqual($0 as? VaultFile.Failure, .unsupportedVersion) }
        XCTAssertThrowsError(try vault.update { _ = try $0.createCategory("업무") })
        XCTAssertEqual(try Data(contentsOf: url), file)
        XCTAssertEqual(try names(), ["vault.nook"])
    }

    // 상황: 사본을 만든 지 29일 · 30일이 지났다. 사본에는 바꾸거나 지운 암호도 들어 있다. 기대: 30일이 지난 뒤에만 지우고 금고는 그대로다.
    func test_사본은_30일이_지나면_지운다() throws {
        let vault = try oldVault()
        try vault.update { _ = try $0.createCategory("업무") }
        let day: TimeInterval = 24 * 60 * 60
        VaultMigrationCopy.removeExpired(beside: url, at: Date().addingTimeInterval(29 * day))
        XCTAssertEqual(try names(), ["vault.nook", "vault.v3.nook"])
        VaultMigrationCopy.removeExpired(beside: url, at: Date().addingTimeInterval(30 * day + 60))
        XCTAssertEqual(try names(), ["vault.nook"])
    }

    // 상황: 버전 3 을 건너뛴 채 오래된 버전 2 금고에서 바로 업데이트한다.
    // 기대: 사본의 이름에 원래 버전이 남고, 보관 기간도 같다. 이름이 섞이면 어느 앱으로 열 수 있는 사본인지 알 수 없다.
    func test_버전_2_금고의_사본도_원래_버전으로_남고_30일_뒤_지운다() throws {
        let source = try sealed(Self.v3.replacingOccurrences(of: #""formatVersion":3"#, with: #""formatVersion":2"#))
        try source.write(to: url)
        try VaultFile(url: url, keySource: keys).update { _ = try $0.createCategory("업무") }
        XCTAssertEqual(try names(), ["vault.nook", "vault.v2.nook"])
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("vault.v2.nook")), source)
        VaultMigrationCopy.removeExpired(beside: url, at: Date().addingTimeInterval(31 * 24 * 60 * 60))
        XCTAssertEqual(try names(), ["vault.nook"])
    }

    // 상황: 마이그레이션 사본이 남은 채 Secrets 를 삭제한다. 기대: 사본도 지운다. 남기면 삭제한 뒤에도 이전 암호가 디스크에 있다.
    func test_앱을_삭제하면_사본도_지운다() throws {
        try oldVault().update { _ = try $0.createCategory("업무") }
        try VaultRemoval(support: directory, defaultFolder: directory.appendingPathComponent("backup"),
                         keyFiles: RunKeyFiles(root: directory.appendingPathComponent("run"))).remove(deletingBackups: false)
        XCTAssertEqual(try names(), [])
    }
}
